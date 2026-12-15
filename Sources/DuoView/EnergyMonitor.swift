import AppKit
import Foundation

/// The GUI apps that have consumed a lot of energy over the last ten minutes.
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
    private static let threshold = 0.20

    /// Per-process ticks sampled as the panel refreshes; old samples fall out of the window.
    private var history: [pid_t: [Sample]] = [:]

    /// Apps whose average CPU usage over the past ten minutes is at or above 20%.
    func heavyApps(limit: Int = 6) -> [AppUsage] {
        let now = mach_absolute_time()
        let cutoff = now - Self.absoluteTicks(for: Self.windowSeconds)

        var current: [pid_t: (user: UInt64, sys: UInt64)] = [:]
        var allPids = [pid_t](repeating: 0, count: 8192)
        let n = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &allPids, Int32(allPids.count * MemoryLayout<pid_t>.size))
        let count = Int(n) / MemoryLayout<pid_t>.size
        if count > 0 {
            for i in 0..<min(count, allPids.count) where allPids[i] > 0 {
                let pid = allPids[i]
                var info = proc_taskinfo()
                let r = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size))
                guard r > 0 else { continue }
                current[pid] = (info.pti_total_user, info.pti_total_system)
            }
        }

        // Append this sample to each process's history, then average over the window.
        var fracs: [pid_t: Double] = [:]
        for (pid, ticks) in current {
            var samples = history[pid] ?? []
            samples.append(Sample(t: now, user: ticks.user, sys: ticks.sys))
            samples.removeAll { $0.t < cutoff }
            history[pid] = samples.isEmpty ? nil : samples
        }
        for pid in history.keys where current[pid] == nil { history[pid] = nil } // process exited
        for (pid, samples) in history {
            guard let first = samples.first, let last = samples.last, last.t > first.t else { continue }
            let dUser = last.user >= first.user ? last.user - first.user : 0
            let dSys = last.sys >= first.sys ? last.sys - first.sys : 0
            let dt = last.t - first.t
            guard dUser + dSys > 0 else { continue }
            fracs[pid] = min(Double(dUser + dSys) / Double(dt), 1.0)
        }

        let ranked = fracs.filter { $0.value >= Self.threshold }
            .sorted { $0.value > $1.value }.prefix(limit)
        var items: [AppUsage] = []
        for (pid, _) in ranked {
            guard let name = appName(for: pid) else { continue }
            items.append(AppUsage(pid: pid, name: name))
        }
        return items
    }

    /// Only real GUI apps count: those with a regular activation policy and a display name.
    private func appName(for pid: pid_t) -> String? {
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.activationPolicy == .regular,
              let name = app.localizedName, !name.isEmpty else { return nil }
        return name
    }

    private static func absoluteTicks(for seconds: Double) -> UInt64 {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return UInt64(seconds * 1e9 * Double(info.denom) / Double(info.numer))
    }
}

extension Battery {
    /// Opens the system Battery settings pane.
    static func openBatterySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
    }
}
