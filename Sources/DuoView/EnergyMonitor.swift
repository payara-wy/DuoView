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
        let t: UInt64
        let user: UInt64
        let sys: UInt64
    }

    private static let windowSeconds: Double = 600
    private static let sampleInterval: TimeInterval = 15
    private static let warmupDelay: TimeInterval = 1
    private static let threshold = 0.20

    /// Per-process ticks recorded by the background timer; old samples fall out of the window.
    private var history: [pid_t: [Sample]] = [:]
    private let sampleQueue = DispatchQueue(label: "DuoView.EnergyMonitor", qos: .utility)
    private var timer: Timer?

    private init() {}

    /// Starts background sampling once. Call on the main thread at launch.
    func start() {
        guard timer == nil else { return }
        recordSample()
        let warmup = Timer(timeInterval: Self.warmupDelay, repeats: false) { [weak self] _ in
            self?.recordSample()
        }
        RunLoop.main.add(warmup, forMode: .common)
        let timer = Timer(timeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            self?.recordSample()
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// GUI apps whose average CPU usage over the available history in the last ten minutes is
    /// at least 20% of the machine's total CPU capacity, highest first.
    func heavyApps(limit: Int = 6) -> [AppUsage] {
        guard limit > 0 else { return [] }
        let now = mach_absolute_time()
        let window = Self.absoluteTicks(for: Self.windowSeconds)
        let cutoff = now >= window ? now - window : 0
        let coreCount = Double(max(ProcessInfo.processInfo.activeProcessorCount, 1))

        var candidates: [(pid: pid_t, name: String, load: Double)] = []
        for (pid, allSamples) in history {
            let samples = allSamples.filter { $0.t >= cutoff }
            guard let first = samples.first, let last = samples.last, last.t > first.t else { continue }
            let dUser = last.user >= first.user ? last.user - first.user : 0
            let dSys = last.sys >= first.sys ? last.sys - first.sys : 0
            let dt = last.t - first.t
            guard dUser + dSys > 0 else { continue }
            let load = (Double(dUser) + Double(dSys)) / Double(dt) / coreCount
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
        sampleQueue.async { [weak self] in
            let sample = Self.collectProcessTicks()
            DispatchQueue.main.async {
                self?.mergeSample(now: sample.now, current: sample.ticks)
            }
        }
    }

    private static func collectProcessTicks() -> (now: UInt64, ticks: [pid_t: (user: UInt64, sys: UInt64)]) {
        let now = mach_absolute_time()
        var current: [pid_t: (user: UInt64, sys: UInt64)] = [:]
        var allPids = [pid_t](repeating: 0, count: 8192)
        let n = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &allPids, Int32(allPids.count * MemoryLayout<pid_t>.size))
        let count = Int(max(n, 0)) / MemoryLayout<pid_t>.size
        for i in 0..<min(count, allPids.count) where allPids[i] > 0 {
            let pid = allPids[i]
            var info = proc_taskinfo()
            let r = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size))
            guard r > 0 else { continue }
            current[pid] = (info.pti_total_user, info.pti_total_system)
        }
        return (now, current)
    }

    private func mergeSample(now: UInt64, current: [pid_t: (user: UInt64, sys: UInt64)]) {
        let window = Self.absoluteTicks(for: Self.windowSeconds)
        let cutoff = now >= window ? now - window : 0
        for (pid, ticks) in current {
            var samples = history[pid] ?? []
            if let last = samples.last, ticks.user < last.user || ticks.sys < last.sys {
                samples.removeAll(keepingCapacity: true) // PID reused or counters reset
            }
            samples.append(Sample(t: now, user: ticks.user, sys: ticks.sys))
            samples.removeAll { $0.t < cutoff }
            history[pid] = samples.isEmpty ? nil : samples
        }
        let exited = history.keys.filter { current[$0] == nil }
        for pid in exited { history[pid] = nil }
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

    private static func absoluteTicks(for seconds: Double) -> UInt64 {
        guard timebase.numer > 0 else { return 0 }
        return UInt64(seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer))
    }
}

extension Battery {
    /// Opens the system Battery settings pane.
    static func openBatterySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
    }
}
