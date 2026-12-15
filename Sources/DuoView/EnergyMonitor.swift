// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import AppKit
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
        let owner: pid_t
        let user: UInt64
        let sys: UInt64
    }

    private struct CollectedSample {
        let cpuTimestamp: UInt64
        let windowTimestamp: UInt64
        let ticks: [ProcessKey: (owner: pid_t, user: UInt64, sys: UInt64)]
    }

    private struct RetiredSegment {
        let startCPU: UInt64
        let endCPU: UInt64
        let windowTimestamp: UInt64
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

    private static let windowSeconds: Double = 600
    private static let minimumObservationSeconds: Double = 60
    private static let sampleInterval: TimeInterval = 15
    private static let warmupDelay: TimeInterval = 1
    private static let threshold = 0.20
    private static let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.size)
    private static let bsdInfoSize = Int32(MemoryLayout<proc_bsdinfo>.size)

    /// Per-process ticks recorded by the background timer; old samples fall out of the window.
    private var history: [ProcessKey: [Sample]] = [:]
    /// Deltas from helpers that exited inside the window, retained until the window expires.
    private var retiredDeltas: [pid_t: [RetiredSegment]] = [:]
    /// Stable PID ownership cache keyed by process start time to survive PID reuse.
    private var ownerCache: [ProcessKey: pid_t] = [:]
    private let sampleQueue = DispatchQueue(label: "DuoView.EnergyMonitor", qos: .utility)
    private var timer: Timer?
    private var warmupTimer: Timer?
    private var isRunning = false
    private var isPaused = false
    private var isCollecting = false
    private var latestSampleID = 0
    private var appliedSampleID = 0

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
        } else {
            isPaused = false
            if AppSettings.shared.showHeavyApps { start() }
        }
    }

    /// GUI apps whose average CPU usage over the available history in the last ten minutes is
    /// at least 20% of the machine's total CPU capacity, highest first.
    func heavyApps(limit: Int = 6) -> [AppUsage] {
        guard limit > 0 else { return [] }
        let nowWindow = mach_continuous_time()
        let cutoff = Self.cutoff(windowNow: nowWindow)
        let minObservation = Self.clockTicks(for: Self.minimumObservationSeconds)
        let coreCount = Double(max(ProcessInfo.processInfo.activeProcessorCount, 1))
        pruneRetired(before: cutoff)

        // Aggregate CPU ticks by the owning GUI application, using the overall observed span
        // for that owner. Retired helper deltas remain part of the owner's total.
        var byOwner: [pid_t: OwnerAggregate] = [:]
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
                var aggregate = byOwner[owner] ?? OwnerAggregate(timestamp: segment.startCPU)
                aggregate.minStart = min(aggregate.minStart, segment.startCPU)
                aggregate.maxEnd = max(aggregate.maxEnd, segment.endCPU)
                aggregate.cpuTicks &+= segment.cpuTicks
                byOwner[owner] = aggregate
            }
        }

        var candidates: [(pid: pid_t, name: String, load: Double)] = []
        for (pid, aggregate) in byOwner {
            let span = aggregate.maxEnd > aggregate.minStart ? aggregate.maxEnd - aggregate.minStart : 0
            guard span >= minObservation else { continue }
            let load = Double(aggregate.cpuTicks) / Double(span) / coreCount
            guard load >= Self.threshold else { continue }
            guard let name = appName(for: pid) else { continue }
            candidates.append((pid, name, load))
        }

        return candidates
            .sorted { $0.load > $1.load }
            .prefix(limit)
            .map { AppUsage(pid: $0.pid, name: $0.name) }
    }

    private func recordSample() {
        guard isRunning, !isCollecting else { return }
        isCollecting = true
        latestSampleID += 1
        let sampleID = latestSampleID

        // AppKit's runningApplications is documented as thread-safe and atomically returned.
        let regularApps: [(pid: pid_t, bundlePrefix: String)] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, app.activationPolicy == .regular,
                  let name = app.localizedName, !name.isEmpty,
                  let bundlePath = app.bundleURL?.path else { return nil }
            return (app.processIdentifier, bundlePath + "/")
        }.sorted { $0.bundlePrefix.count > $1.bundlePrefix.count }

        sampleQueue.async { [weak self] in
            guard let self else { return }
            let sample = self.collectProcessTicks(regularApps: regularApps)
            DispatchQueue.main.async {
                guard self.isRunning, sampleID > self.appliedSampleID else { return }
                self.isCollecting = false
                self.appliedSampleID = sampleID
                self.mergeSample(cpuNow: sample.cpuTimestamp,
                                 windowNow: sample.windowTimestamp,
                                 current: sample.ticks)
            }
        }
    }

    private func collectProcessTicks(
        regularApps: [(pid: pid_t, bundlePrefix: String)]
    ) -> CollectedSample {
        let cpuNow = mach_absolute_time()
        let windowNow = mach_continuous_time()
        let regularSet = Set(regularApps.map(\.pid))

        // The return value of proc_listallpids is a PID count, not a byte count.
        // Iterate nonzero entries instead of relying on that return-value convention.
        let count = proc_listallpids(nil, 0)
        guard count > 0 else {
            return CollectedSample(cpuTimestamp: cpuNow, windowTimestamp: windowNow, ticks: [:])
        }
        var allPIDs = [pid_t](repeating: 0, count: Int(count) * 2)
        let returned = proc_listallpids(&allPIDs, Int32(allPIDs.count * MemoryLayout<pid_t>.size))
        guard returned > 0 else {
            return CollectedSample(cpuTimestamp: cpuNow, windowTimestamp: windowNow, ticks: [:])
        }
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
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        func owner(for pid: pid_t) -> pid_t? {
            guard let key = keyOf[pid] else { return nil }
            activeKeys.insert(key)
            if let cached = ownerCache[key], regularSet.contains(cached) { return cached }

            var current = pid
            var hops = 0
            while current > 1 && hops < 16 {
                if regularSet.contains(current) {
                    ownerCache[key] = current
                    return current
                }
                guard let parent = ppidOf[current], parent != current else { break }
                current = parent
                hops += 1
            }
            // Safari/WebKit and other launchd-hosted helpers are not descendants
            // of the GUI app, but their executable still lives inside its bundle.
            if proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 {
                let path = String(cString: pathBuffer)
                if let match = regularApps.first(where: { path.hasPrefix($0.bundlePrefix) }) {
                    ownerCache[key] = match.pid
                    return match.pid
                }
            }
            return nil
        }

        var current: [ProcessKey: (owner: pid_t, user: UInt64, sys: UInt64)] = [:]
        for (pid, key) in keyOf {
            guard let ownerPID = owner(for: pid) else { continue }
            var info = proc_taskinfo()
            let r = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Self.taskInfoSize)
            guard r == Self.taskInfoSize else { continue }
            current[key] = (ownerPID, info.pti_total_user, info.pti_total_system)
        }
        ownerCache = ownerCache.filter { activeKeys.contains($0.key) }
        return CollectedSample(cpuTimestamp: cpuNow, windowTimestamp: windowNow, ticks: current)
    }

    private func mergeSample(cpuNow: UInt64, windowNow: UInt64,
                             current: [ProcessKey: (owner: pid_t, user: UInt64, sys: UInt64)]) {
        let cutoff = Self.cutoff(windowNow: windowNow)
        for (key, ticks) in current {
            var samples = history[key] ?? []
            samples.removeAll { $0.windowTimestamp < cutoff }
            if let last = samples.last, ticks.user < last.user || ticks.sys < last.sys {
                samples.removeAll(keepingCapacity: true)
            }
            samples.append(Sample(cpuTimestamp: cpuNow, windowTimestamp: windowNow,
                                  owner: ticks.owner, user: ticks.user, sys: ticks.sys))
            history[key] = samples.isEmpty ? nil : samples
        }

        let currentKeys = Set(current.keys)
        let exited = history.keys.filter { !currentKeys.contains($0) }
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
                                               windowTimestamp: next.windowTimestamp,
                                               cpuTicks: ticks)
                            )
                        }
                    }
                }
            }
            history[key] = nil
        }
        pruneRetired(before: cutoff)
    }

    private func pruneRetired(before cutoff: UInt64) {
        for (owner, segments) in retiredDeltas {
            let kept = segments.filter { $0.windowTimestamp >= cutoff }
            if kept.isEmpty {
                retiredDeltas[owner] = nil
            } else {
                retiredDeltas[owner] = kept
            }
        }
    }

    /// Only real GUI apps count: those with a regular activation policy and a display name.
    private func appName(for pid: pid_t) -> String? {
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.activationPolicy == .regular,
              let name = app.localizedName, !name.isEmpty else { return nil }
        return name
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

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
