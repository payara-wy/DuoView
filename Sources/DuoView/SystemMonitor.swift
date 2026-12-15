import Combine
import CoreWLAN
import Foundation
import IOKit.ps

struct Battery: Equatable {
    var level: Double
    var isCharging: Bool
    var isPluggedIn: Bool
    var isLowPowerMode = false

    /// The three power states IOKit can actually distinguish:
    /// charging (on AC and charging), plugged in (on AC, full or paused), or on battery.
    enum State { case onBattery, charging, pluggedIn }
    var state: State {
        if isCharging { return .charging }
        if isPluggedIn { return .pluggedIn }
        return .onBattery
    }
}

enum WiFi: Equatable {
    case off
    case disconnected
    case connected(bars: Int)
}

struct Usage: Equatable {
    var used: Double
    var total: Double
    var fraction: Double { total > 0 ? min(max(used / total, 0), 1) : 0 }
}

struct Snapshot: Equatable {
    var battery: Battery?
    var wifi: WiFi = .disconnected
    var volume: Double?
    var isMuted = false
    var isBluetoothOutput = false
}

/// Polls system state every two seconds; volume changes arrive immediately.
final class SystemMonitor: ObservableObject {
    @Published private(set) var snapshot = Snapshot()

    private let audio = AudioVolume()
    private var timer: Timer?

    init() {
        audio.onChange = { [weak self] in self?.refreshVolume() }
        refreshVolume()
        refresh()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        var next = snapshot
        next.battery = Self.readBattery()
        next.wifi = Self.readWiFi()
        next.volume = audio.level
        next.isMuted = audio.isMuted
        next.isBluetoothOutput = audio.isBluetooth
        if next != snapshot { snapshot = next }
    }

    private func refreshVolume() {
        var next = snapshot
        next.volume = audio.level
        next.isMuted = audio.isMuted
        next.isBluetoothOutput = audio.isBluetooth
        if next != snapshot { snapshot = next }
    }

    // MARK: - Readers

    private static func readBattery() -> Battery? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return Battery(level: Double(current) / Double(max),
                           isCharging: d[kIOPSIsChargingKey] as? Bool ?? false,
                           isPluggedIn: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                           isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        }
        return nil
    }

    private static func readWiFi() -> WiFi {
        guard let interface = CWWiFiClient.shared().interface(), interface.powerOn() else { return .off }
        let rssi = interface.rssiValue() // 0 when not associated
        guard rssi != 0 else { return .disconnected }
        return .connected(bars: rssi >= -65 ? 3 : rssi >= -75 ? 2 : 1)
    }

    /// App + wired + compressed, the same parts Activity Monitor adds up for "Memory Used".
    static func readMemory() -> Usage? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pages = Double(stats.internal_page_count) - Double(stats.purgeable_count)
            + Double(stats.wire_count) + Double(stats.compressor_page_count)
        return Usage(used: pages * Double(getpagesize()), total: Double(ProcessInfo.processInfo.physicalMemory))
    }
}

/// Each reader keeps its own previous sample, so separate users do not disturb each other.
final class CPULoad {
    private var lastTicks: (busy: UInt64, total: UInt64)?

    /// Load across all cores since the previous call; nil on the first one.
    func read() -> Double? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let (user, system, idle, nice) = load.cpu_ticks
        let busy = UInt64(user) + UInt64(system) + UInt64(nice)
        let total = busy + UInt64(idle)
        defer { lastTicks = (busy, total) }
        guard let last = lastTicks, total > last.total, busy >= last.busy else { return nil }
        return Double(busy - last.busy) / Double(total - last.total)
    }
}
