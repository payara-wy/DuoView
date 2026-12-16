// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import AppKit
import Darwin
import Foundation

/// The GUI apps that have used a large share of total CPU capacity over the last ten minutes.
/// Energy impact has no public API; average CPU usage across the window is a stable proxy.
final class EnergyMonitor {
    static let shared = EnergyMonitor()

    struct AppUsage {
        let pid: pid_t
        let name: String
    }

    private struct Sample {
        /// mach_absolute_time() ticks: used only for CPU deltas and CPU load denominator.
        let cpuTimestamp: UInt64
        /// mach_continuous_time() ticks: used only for the ten-minute window and cutoff.
        let windowTimestamp: UInt64
        let owner: ProcessKey
        let user: UInt64
        let sys: UInt64
        /// Wall-clock second of this sample.
        let wallSec: UInt64
        /// Wall-clock second of the sample before this one; zero when unknown.
        let previousWallSec: UInt64
    }

    private struct CollectedSample {
        let cpuTimestamp: UInt64
        let windowTimestamp: UInt64
        let ticks: [ProcessKey: (owner: ProcessKey, user: UInt64, sys: UInt64)]
    }

    private struct RetiredSegment {
        let startCPU: UInt64
        let endCPU: UInt64
        let startWindow: UInt64
        let endWindow: UInt64
        let cpuTicks: UInt64
    }

    private struct OwnerAggregate {
        var cpuTicks: UInt64 = 0
        var minStart: UInt64
        var maxEnd: UInt64

        init(timestamp: UInt64) {
            minStart = timestamp
            maxEnd = timestamp
        }
    }

    private struct ProcessKey: Hashable {
        let pid: pid_t
        let startSec: UInt64
        let startUsec: UInt64
    }

    private struct RawRegularApp {
        let pid: pid_t
        let bundleURL: URL
    }

    private struct RegularApp {
        let pid: pid_t
        let bundlePrefixes: [String]
    }

    private enum CachedOwner {
        case owned(ProcessKey)
        case unowned
    }

    private typealias ResponsibilityFn = @convention(c) (pid_t) -> pid_t
    private static let responsiblePID: ResponsibilityFn? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibilityFn.self)
    }()

    private static let windowSeconds: Double = 600
    private static let minimumObservationSeconds: Double = 20
    private static let sampleInterval: TimeInterval = 5
    private static let warmupDelay: TimeInterval = 1
    private static let singleCoreThreshold: Double = 0.80
    private static let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.size)
    private static let bsdInfoSize = Int32(MemoryLayout<proc_bsdinfo>.size)

    /// Per-process ticks recorded by the background timer; old samples fall out of the window.
    private var history: [ProcessKey: [Sample]] = [:]
    /// Deltas from helpers that exited inside the window, retained until the window expires.
    private var retiredDeltas: [ProcessKey: [RetiredSegment]] = [:]
    /// Stable PID ownership cache keyed by process start time to survive PID reuse.
    private var ownerCache: [ProcessKey: CachedOwner] = [:]
    private var lastRegularKeys: Set<ProcessKey> = []
    /// Resolved bundle prefixes cached by URL; only accessed on sampleQueue.
    private var bundlePrefixCache: [URL: [String]] = [:]
    private let sampleQueue = DispatchQueue(label: "DuoView.EnergyMonitor", qos: .utility)
    private var timer: Timer?
    private var warmupTimer: Timer?
    private var isRunning = false
    private var isPaused = false
    private var isCollecting = false
    private var latestSampleID = 0
    private var appliedSampleID = 0
    /// Wall-clock second of the previous completed sample; used to detect processes born inside the sample window.
    private var lastSampleWallSec: UInt64 = 0

    private init() {}

    /// Starts background sampling once. Call on the main thread at launch.
    func start() {
        guard timer == nil, !isPaused else { return }
        isRunning = true
        recordSample()
        let warmup = Timer(timeInterval: Self.warmupDelay, repeats: false) { [weak self] _ in
            self?.recordSample()
        }
        RunLoop.main.add(warmup, forMode: .common)
        warmupTimer = warmup
        let timer = Timer(timeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            self?.recordSample()
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops sampling and discards history so a later enable starts cleanly.
    func stop() {
        isRunning = false
        warmupTimer?.invalidate()
        warmupTimer = nil
        timer?.invalidate()
        timer = nil
        latestSampleID += 1
        appliedSampleID = latestSampleID
        isCollecting = false
        history.removeAll()
        retiredDeltas.removeAll()
        lastSampleWallSec = 0
        sampleQueue.async { [weak self] in
            self?.ownerCache.removeAll()
            self?.lastRegularKeys.removeAll()
            self?.bundlePrefixCache.removeAll()
        }
    }

    /// Pauses sampling while keeping history, e.g. while the screen is asleep.
    func setPaused(_ paused: Bool) {
        if paused {
            isPaused = true
            isRunning = false
            warmupTimer?.invalidate()
            warmupTimer = nil
            timer?.invalidate()
            timer = nil
            latestSampleID += 1
            appliedSampleID = latestSampleID
            isCollecting = false
            lastSampleWallSec = 0
        } else {
            isPaused = false
            if AppSettings.shared.showHeavyApps { start() }
        }
    }

    /// GUI apps whose average CPU usage over the available history in the last ten minutes is
    /// at least 0.8 of one CPU core, highest first.
    func heavyApps(limit: Int = 6) -> [AppUsage] {
        guard limit > 0 else { return [] }
        let nowCPU = mach_absolute_time()
        let nowWindow = mach_continuous_time()
        let cutoff = Self.cutoff(windowNow: nowWindow)
        let minObservation = Self.clockTicks(for: Self.minimumObservationSeconds)
        let maxWindowTicks = Self.clockTicks(for: Self.windowSeconds)
        pruneRetired(before: cutoff)

        // Aggregate CPU ticks by the owning GUI application, using the overall observed span
        // for that owner. Retired helper deltas remain part of the owner's total.
        var byOwner: [ProcessKey: OwnerAggregate] = [:]
        for (_, allSamples) in history {
            let samples = allSamples.filter { $0.windowTimestamp >= cutoff }
            guard samples.count >= 2,
                  let first = samples.first,
                  let last = samples.last,
                  last.cpuTimestamp > first.cpuTimestamp,
                  last.user >= first.user, last.sys >= first.sys else { continue }
            let owner = last.owner
            var aggregate = byOwner[owner] ?? OwnerAggregate(timestamp: first.cpuTimestamp)
            aggregate.minStart = min(aggregate.minStart, first.cpuTimestamp)
            aggregate.maxEnd = max(aggregate.maxEnd, last.cpuTimestamp)
            aggregate.cpuTicks &+= (last.user - first.user) &+ (last.sys - first.sys)
            byOwner[owner] = aggregate
        }

        for (owner, segments) in retiredDeltas {
            for segment in segments where segment.endCPU > segment.startCPU && segment.cpuTicks > 0 {
                guard segment.endWindow >= cutoff else { continue }
                let effectiveTicks: UInt64
                let effectiveStartCPU: UInt64
                if segment.startWindow < cutoff && segment.endWindow > segment.startWindow {
                    let totalWindow = Double(segment.endWindow - segment.startWindow)
                    let inWindow = Double(segment.endWindow - cutoff)
                    let ratio = min(1.0, max(0.0, inWindow / totalWindow))
                    effectiveTicks = UInt64(Double(segment.cpuTicks) * ratio)
                    let cpuSpan = Double(segment.endCPU - segment.startCPU)
                    effectiveStartCPU = segment.endCPU - UInt64(cpuSpan * ratio)
                } else {
                    effectiveTicks = segment.cpuTicks
                    effectiveStartCPU = segment.startCPU
                }
                guard effectiveTicks > 0, segment.endCPU > effectiveStartCPU else { continue }
                var aggregate = byOwner[owner] ?? OwnerAggregate(timestamp: effectiveStartCPU)
                aggregate.minStart = min(aggregate.minStart, effectiveStartCPU)
                aggregate.maxEnd = max(aggregate.maxEnd, segment.endCPU)
                aggregate.cpuTicks &+= effectiveTicks
                byOwner[owner] = aggregate
            }
        }

        var candidates: [(key: ProcessKey, name: String, load: Double)] = []
        for (ownerKey, aggregate) in byOwner {
            let endCPU = max(aggregate.maxEnd, nowCPU)
            let span = min(endCPU > aggregate.minStart ? endCPU - aggregate.minStart : 0, maxWindowTicks)
            guard span >= minObservation else { continue }
            let singleCoreLoad = Double(aggregate.cpuTicks) / Double(span)
            guard singleCoreLoad >= Self.singleCoreThreshold else { continue }
            guard let name = appName(for: ownerKey) else { continue }
            candidates.append((ownerKey, name, singleCoreLoad))
        }

        return candidates
            .sorted { $0.load > $1.load }
            .prefix(limit)
            .map { AppUsage(pid: $0.key.pid, name: $0.name) }
    }

    private func recordSample() {
        guard isRunning, !isCollecting else { return }
        isCollecting = true
        latestSampleID += 1
        let sampleID = latestSampleID

        // AppKit's runningApplications is documented as thread-safe and atomically returned.
        let rawApps: [RawRegularApp] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, app.activationPolicy == .regular,
                  let name = app.localizedName, !name.isEmpty,
                  let url = app.bundleURL else { return nil }
            return RawRegularApp(pid: app.processIdentifier, bundleURL: url)
        }

        sampleQueue.async { [weak self] in
            guard let self else { return }
            let regularApps = self.resolveRegularApps(rawApps)
            let sample = self.collectProcessTicks(regularApps: regularApps)
            DispatchQueue.main.async {
                guard self.isRunning, sampleID > self.appliedSampleID else { return }
                self.isCollecting = false
                self.appliedSampleID = sampleID
                guard let sample else { return }
                self.mergeSample(cpuNow: sample.cpuTimestamp,
                                 windowNow: sample.windowTimestamp,
                                 current: sample.ticks)
            }
        }
    }

    private func resolveRegularApps(_ rawApps: [RawRegularApp]) -> [RegularApp] {
        let activeURLs = Set(rawApps.map(\.bundleURL))
        bundlePrefixCache = bundlePrefixCache.filter { activeURLs.contains($0.key) }
        return rawApps.map { raw in
            let prefixes: [String]
            if let cached = bundlePrefixCache[raw.bundleURL] {
                prefixes = cached
            } else {
                var list = [raw.bundleURL.path + "/"]
                if let canonical = Self.canonicalPath(raw.bundleURL.path) {
                    let prefix = canonical + "/"
                    if !list.contains(prefix) { list.append(prefix) }
                }
                let resolved = raw.bundleURL.resolvingSymlinksInPath().path + "/"
                if !list.contains(resolved) { list.append(resolved) }
                bundlePrefixCache[raw.bundleURL] = list
                prefixes = list
            }
            return RegularApp(pid: raw.pid, bundlePrefixes: prefixes)
        }.sorted {
            ($0.bundlePrefixes.map(\.count).max() ?? 0) > ($1.bundlePrefixes.map(\.count).max() ?? 0)
        }
    }

    private func collectProcessTicks(regularApps: [RegularApp]) -> CollectedSample? {
        let cpuNow = mach_absolute_time()
        let windowNow = mach_continuous_time()
        let regularSet = Set(regularApps.map(\.pid))

        // The return value of proc_listallpids is a PID count, not a byte count.
        // Iterate nonzero entries instead of relying on that return-value convention.
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var allPIDs = [pid_t](repeating: 0, count: Int(count) * 2)
        let returned = proc_listallpids(&allPIDs, Int32(allPIDs.count * MemoryLayout<pid_t>.size))
        guard returned > 0 else { return nil }
        let pids = allPIDs.filter { $0 > 0 }

        var ppidOf: [pid_t: pid_t] = [:]
        var keyOf: [pid_t: ProcessKey] = [:]
        for pid in pids {
            var bsd = proc_bsdinfo()
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Self.bsdInfoSize) == Self.bsdInfoSize {
                ppidOf[pid] = pid_t(bsd.pbi_ppid)
                keyOf[pid] = ProcessKey(pid: pid,
                                        startSec: bsd.pbi_start_tvsec,
                                        startUsec: bsd.pbi_start_tvusec)
            }
        }

        var activeKeys = Set<ProcessKey>()
        let regularKeys = Set(regularApps.compactMap { keyOf[$0.pid] })
        if regularKeys != lastRegularKeys {
            ownerCache = ownerCache.filter {
                if case .owned = $0.value { return true }
                return false
            }
            lastRegularKeys = regularKeys
        }
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        func owner(for pid: pid_t) -> ProcessKey? {
            guard let key = keyOf[pid] else { return nil }
            activeKeys.insert(key)
            if let cached = ownerCache[key] {
                switch cached {
                case .owned(let ownerKey) where regularKeys.contains(ownerKey):
                    return ownerKey
                case .unowned:
                    return nil
                case .owned:
                    break // Original owner exited; resolve again.
                }
            }

            // 1. The process itself is a regular GUI app.
            if regularSet.contains(pid) {
                ownerCache[key] = .owned(key)
                return key
            }

            // 2. Nearest GUI ancestor in the ppid chain.
            var current = ppidOf[pid] ?? 0
            var hops = 0
            while current > 1 && hops < 16 {
                if regularSet.contains(current), let ownerKey = keyOf[current] {
                    ownerCache[key] = .owned(ownerKey)
                    return ownerKey
                }
                guard let parent = ppidOf[current], parent != current else { break }
                current = parent
                hops += 1
            }

            // 3. launchd/XPC-hosted helpers such as Safari WebContent.
            if let fn = Self.responsiblePID {
                let responsible = fn(pid)
                if responsible > 0, let responsibleKey = keyOf[responsible],
                   regularSet.contains(responsible) {
                    ownerCache[key] = .owned(responsibleKey)
                    return responsibleKey
                }
            }

            // 4. Bundle path fallback, only when unambiguous across same-bundle instances.
            if proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 {
                let path = String(cString: pathBuffer)
                let scored: [(app: RegularApp, matchLen: Int)] = regularApps.compactMap { app in
                    guard let len = app.bundlePrefixes.filter({ path.hasPrefix($0) }).map(\.count).max() else {
                        return nil
                    }
                    return (app, len)
                }
                if let bestLen = scored.map(\.matchLen).max() {
                    let bestMatches = scored.filter { $0.matchLen == bestLen }
                    if bestMatches.count == 1, let ownerKey = keyOf[bestMatches[0].app.pid] {
                        ownerCache[key] = .owned(ownerKey)
                        return ownerKey
                    }
                }
            }
            ownerCache[key] = .unowned
            return nil
        }

        var current: [ProcessKey: (owner: ProcessKey, user: UInt64, sys: UInt64)] = [:]
        for (pid, key) in keyOf {
            guard let ownerKey = owner(for: pid) else { continue }
            var info = proc_taskinfo()
            let r = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Self.taskInfoSize)
            guard r == Self.taskInfoSize else { continue }
            current[key] = (ownerKey, info.pti_total_user, info.pti_total_system)
        }
        ownerCache = ownerCache.filter { activeKeys.contains($0.key) }
        return CollectedSample(cpuTimestamp: cpuNow, windowTimestamp: windowNow, ticks: current)
    }

    private func mergeSample(cpuNow: UInt64, windowNow: UInt64,
                             current: [ProcessKey: (owner: ProcessKey, user: UInt64, sys: UInt64)]) {
        let cutoff = Self.cutoff(windowNow: windowNow)
        let previousWallSec = lastSampleWallSec
        let currentWallSec = UInt64(max(0, Date().timeIntervalSince1970))
        lastSampleWallSec = currentWallSec
        for (key, ticks) in current {
            var samples = history[key] ?? []
            samples.removeAll { $0.windowTimestamp < cutoff }
            if let last = samples.last, ticks.user < last.user || ticks.sys < last.sys {
                samples.removeAll(keepingCapacity: true)
            }
            samples.append(Sample(cpuTimestamp: cpuNow, windowTimestamp: windowNow,
                                  owner: ticks.owner, user: ticks.user, sys: ticks.sys,
                                  wallSec: currentWallSec, previousWallSec: previousWallSec))
            history[key] = samples.isEmpty ? nil : samples
        }

        let currentKeys = Set(current.keys)
        let exited = history.keys.filter { !currentKeys.contains($0) }
        let maxSingleIntervalSec = UInt64(Self.sampleInterval * 3)
        for key in exited {
            if let raw = history[key] {
                let samples = raw.filter { $0.windowTimestamp >= cutoff }
                if samples.count >= 2 {
                    for i in 0..<(samples.count - 1) {
                        let prev = samples[i]
                        let next = samples[i + 1]
                        guard next.cpuTimestamp > prev.cpuTimestamp,
                              next.user >= prev.user, next.sys >= prev.sys else { continue }
                        let ticks = (next.user - prev.user) &+ (next.sys - prev.sys)
                        if ticks > 0 {
                            retiredDeltas[next.owner, default: []].append(
                                RetiredSegment(startCPU: prev.cpuTimestamp,
                                               endCPU: next.cpuTimestamp,
                                               startWindow: prev.windowTimestamp,
                                               endWindow: next.windowTimestamp,
                                               cpuTicks: ticks)
                            )
                        }
                    }
                } else if samples.count == 1, let sample = samples.first,
                          sample.previousWallSec > 0,
                          sample.wallSec >= sample.previousWallSec,
                          sample.wallSec - sample.previousWallSec <= maxSingleIntervalSec,
                          key.startSec >= sample.previousWallSec {
                    // Born and exited within a single sample interval: attribute its total ticks.
                    let ticks = sample.user &+ sample.sys
                    if ticks > 0, cpuNow > sample.cpuTimestamp {
                        retiredDeltas[sample.owner, default: []].append(
                            RetiredSegment(startCPU: sample.cpuTimestamp,
                                           endCPU: cpuNow,
                                           startWindow: sample.windowTimestamp,
                                           endWindow: windowNow,
                                           cpuTicks: ticks)
                        )
                    }
                }
            }
            history[key] = nil
        }
        pruneRetired(before: cutoff)
    }

    private func pruneRetired(before cutoff: UInt64) {
        for (owner, segments) in retiredDeltas {
            let kept = segments.filter { $0.endWindow >= cutoff }
            if kept.isEmpty {
                retiredDeltas[owner] = nil
            } else {
                retiredDeltas[owner] = kept
            }
        }
    }

    /// Only real GUI apps count: those with a regular activation policy and a display name.
    private func appName(for ownerKey: ProcessKey) -> String? {
        var bsd = proc_bsdinfo()
        guard proc_pidinfo(ownerKey.pid, PROC_PIDTBSDINFO, 0, &bsd, Self.bsdInfoSize) == Self.bsdInfoSize,
              UInt64(bsd.pbi_start_tvsec) == ownerKey.startSec,
              UInt64(bsd.pbi_start_tvusec) == ownerKey.startUsec,
              let app = NSRunningApplication(processIdentifier: ownerKey.pid),
              app.activationPolicy == .regular,
              let name = app.localizedName, !name.isEmpty else { return nil }
        return name
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    private static func canonicalPath(_ path: String) -> String? {
        path.withCString { cPath in
            guard let resolved = realpath(cPath, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    private static func clockTicks(for seconds: Double) -> UInt64 {
        guard timebase.numer > 0 else { return 0 }
        return UInt64(seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer))
    }

    private static func cutoff(windowNow: UInt64) -> UInt64 {
        let window = clockTicks(for: windowSeconds)
        return windowNow >= window ? windowNow - window : 0
    }
}

extension Battery {
    /// Opens the system Battery settings pane.
    static func openBatterySettings(hasBattery: Bool = true) {
        let primary = hasBattery
            ? "x-apple.systempreferences:com.apple.Battery-Settings.extension"
            : "x-apple.systempreferences:com.apple.EnergySaver-Settings.extension"
        if let url = URL(string: primary), NSWorkspace.shared.open(url) { return }
        if let fallback = URL(string: "x-apple.systempreferences:") {
            NSWorkspace.shared.open(fallback)
        }
    }
}
