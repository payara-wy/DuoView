// SPDX-License-Identifier: Apache-2.0
// Portions adapted from Status Trio (https://github.com/lingyired/status-trio),
// Copyright 2026 lingyired, licensed under the Apache License, Version 2.0.
// Modifications Copyright 2026 payara.
//
// Changes: adapted and simplified for DuoView.

import Combine
import CoreWLAN
import Foundation
import IOKit.ps
import Network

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

enum NetworkDisplay: Equatable {
    case off
    case disconnected
    /// `nil` means the interface is associated but no valid RSSI is available yet.
    case connected(bars: Int?)
    case hotspot
    case ethernet

    /// The original project's three-bar Wi-Fi scale.
    static func wifiBars(forRSSI rssi: Int) -> Int {
        switch rssi {
        case (-70)...:
            return 3
        case -78 ... -71:
            return 2
        case -88 ... -79:
            return 1
        default:
            return 0
        }
    }
}

struct Usage: Equatable {
    var used: Double
    var total: Double
    var fraction: Double { total > 0 ? min(max(used / total, 0), 1) : 0 }
}

struct Snapshot: Equatable {
    var battery: Battery?
    var network: NetworkDisplay = .disconnected
    var volume: Double?
    var isMuted = false
    var isBluetoothOutput = false
}

private struct NetworkPathInfo: Equatable, Sendable {
    var satisfied = false
    var wired = false
    var wireless = false
    var expensive = false
}

private final class WiFiEventBridge: NSObject, CWEventDelegate {
    var onChange: (() -> Void)?

    func powerStateDidChangeForWiFiInterface(withName interfaceName: String) {
        onChange?()
    }

    func linkDidChangeForWiFiInterface(withName interfaceName: String) {
        onChange?()
    }

    func linkQualityDidChangeForWiFiInterface(withName interfaceName: String,
                                              rssi: Int, transmitRate: Double) {
        onChange?()
    }
}

/// Samples system state on a private serial queue; UI snapshots are published on the main queue.
final class SystemMonitor: ObservableObject {
    @Published private(set) var snapshot = Snapshot()

    private let sampleQueue = DispatchQueue(label: "DuoView.SystemMonitor", qos: .utility)
    private let audio = AudioVolume()
    private let pathMonitor = NWPathMonitor()
    private let physicalPathMonitor = NWPathMonitor(prohibitedInterfaceTypes: [.other])
    private let pathQueue = DispatchQueue(label: "DuoView.NetworkPath")
    private let wifiBridge = WiFiEventBridge()
    private var pathInfo: NetworkPathInfo?
    private var physicalPathInfo: NetworkPathInfo?
    private var lastValidRSSI: (value: Int, uptime: TimeInterval)?
    private var latest = Snapshot()
    private var timer: DispatchSourceTimer?
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var lowPowerObserver: NSObjectProtocol?
    private var wifiEventsStarted = false
    private var isPaused = false

    init() {
        audio.onChange = { [weak self] in
            self?.sampleQueue.async { [weak self] in self?.refreshAudioOnQueue() }
        }
        wifiBridge.onChange = { [weak self] in
            self?.sampleQueue.async { [weak self] in self?.refreshNetworkOnQueue() }
        }
        startPathMonitoring()
        startBatteryMonitoring()
        startWiFiMonitoring()
        sampleQueue.async { [weak self] in self?.refreshOnQueue() }
        startTimer()
    }

    deinit {
        stop()
    }

    /// Called on the main thread during termination; also safe to call multiple times.
    func stop() {
        timer?.cancel()
        timer = nil
        stopBatteryMonitoring()
        stopWiFiMonitoring()
        pathMonitor.cancel()
        physicalPathMonitor.cancel()
    }

    /// Low-frequency fallback for cases where an event was missed.
    private func startTimer() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: sampleQueue)
        t.schedule(deadline: .now() + .seconds(30), repeating: .seconds(30), leeway: .seconds(3))
        t.setEventHandler { [weak self] in self?.refreshOnQueue() }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func startBatteryMonitoring() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<SystemMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.sampleQueue.async { [weak monitor] in monitor?.refreshBatteryOnQueue() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = source
        }
        lowPowerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.sampleQueue.async { [weak self] in self?.refreshBatteryOnQueue() }
        }
    }

    private func stopBatteryMonitoring() {
        if let source = powerSourceRunLoopSource {
            powerSourceRunLoopSource = nil
            let cleanup = {
                CFRunLoopSourceInvalidate(source)
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            if Thread.isMainThread {
                cleanup()
            } else {
                DispatchQueue.main.sync(execute: cleanup)
            }
        }
        if let observer = lowPowerObserver {
            lowPowerObserver = nil
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func startWiFiMonitoring() {
        let client = CWWiFiClient.shared()
        client.delegate = wifiBridge
        let events: [CWEventType] = [.powerDidChange, .linkDidChange, .linkQualityDidChange]
        for event in events {
            try? client.startMonitoringEvent(with: event)
        }
        wifiEventsStarted = true
    }

    private func stopWiFiMonitoring() {
        guard wifiEventsStarted else { return }
        wifiEventsStarted = false
        let client = CWWiFiClient.shared()
        try? client.stopMonitoringAllEvents()
        if client.delegate === wifiBridge {
            client.delegate = nil
        }
    }

    private func startPathMonitoring() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let info = NetworkPathInfo(
                satisfied: path.status == .satisfied,
                wired: path.usesInterfaceType(.wiredEthernet),
                wireless: path.usesInterfaceType(.wifi),
                expensive: path.isExpensive
            )
            guard let self else { return }
            self.sampleQueue.async { [weak self] in
                guard let self else { return }
                self.pathInfo = info
                self.refreshNetworkOnQueue()
            }
        }
        physicalPathMonitor.pathUpdateHandler = { [weak self] path in
            let info = NetworkPathInfo(
                satisfied: path.status == .satisfied,
                wired: path.usesInterfaceType(.wiredEthernet),
                wireless: path.usesInterfaceType(.wifi),
                expensive: path.isExpensive
            )
            guard let self else { return }
            self.sampleQueue.async { [weak self] in
                guard let self else { return }
                self.physicalPathInfo = info
                self.refreshNetworkOnQueue()
            }
        }
        pathMonitor.start(queue: pathQueue)
        physicalPathMonitor.start(queue: pathQueue)
    }

    func refresh() {
        sampleQueue.async { [weak self] in self?.refreshOnQueue() }
    }

    func setPaused(_ paused: Bool) {
        if paused {
            stopTimer()
            stopWiFiMonitoring()
            sampleQueue.async { [weak self] in
                guard let self else { return }
                self.isPaused = true
                self.lastValidRSSI = nil
            }
        } else {
            startWiFiMonitoring()
            sampleQueue.async { [weak self] in
                guard let self else { return }
                self.isPaused = false
                self.refreshOnQueue()
            }
            startTimer()
        }
    }

    private func refreshOnQueue() {
        guard !isPaused else { return }
        var next = latest
        next.battery = Self.readBattery()
        next.network = readNetwork()
        let audioState = audio.snapshot
        next.volume = audioState.level
        next.isMuted = audioState.isMuted
        next.isBluetoothOutput = audioState.isBluetooth
        publishIfChanged(next)
    }

    private func refreshBatteryOnQueue() {
        guard !isPaused else { return }
        var next = latest
        next.battery = Self.readBattery()
        publishIfChanged(next)
    }

    private func refreshAudioOnQueue() {
        guard !isPaused else { return }
        var next = latest
        let audioState = audio.snapshot
        next.volume = audioState.level
        next.isMuted = audioState.isMuted
        next.isBluetoothOutput = audioState.isBluetooth
        publishIfChanged(next)
    }

    private func refreshNetworkOnQueue() {
        guard !isPaused else { return }
        var next = latest
        next.network = readNetwork()
        publishIfChanged(next)
    }

    private func publishIfChanged(_ next: Snapshot) {
        guard next != latest else { return }
        latest = next
        DispatchQueue.main.async { [weak self] in self?.snapshot = next }
    }

    // MARK: - Readers

    private static func readBattery() -> Battery? {
        guard let infoRef = IOPSCopyPowerSourcesInfo() else { return nil }
        let info = infoRef.takeRetainedValue()
        guard let sourcesRef = IOPSCopyPowerSourcesList(info) else { return nil }
        let sources = sourcesRef.takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return Battery(level: min(Swift.max(Double(current) / Double(max), 0), 1),
                           isCharging: d[kIOPSIsChargingKey] as? Bool ?? false,
                           isPluggedIn: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                           isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        }
        return nil
    }

    private func readNetwork() -> NetworkDisplay {
        let effectivePath = physicalPathInfo ?? pathInfo
        if let p = effectivePath, p.satisfied {
            if p.expensive && (p.wired || p.wireless) {
                lastValidRSSI = nil
                return .hotspot
            }
            if p.wired {
                lastValidRSSI = nil
                return .ethernet
            }
        }
        guard let interface = CWWiFiClient.shared().interface() else {
            lastValidRSSI = nil
            return .off
        }
        guard interface.powerOn() else {
            lastValidRSSI = nil
            return .off
        }
        guard interface.serviceActive(),
              interface.wlanChannel() != nil,
              interface.activePHYMode() != .modeNone else {
            lastValidRSSI = nil
            return .disconnected
        }

        // CoreWLAN occasionally reports 0 while the interface stays associated.
        // Reuse the last good reading briefly, as the original project does.
        let now = Self.continuousSeconds()
        let rawRSSI = interface.rssiValue()
        let rssi: Int?
        if rawRSSI < 0 {
            lastValidRSSI = (rawRSSI, now)
            rssi = rawRSSI
        } else if let cached = lastValidRSSI, now >= cached.uptime,
                  now - cached.uptime <= 30 {
            rssi = cached.value
        } else {
            rssi = nil
        }

        if let effectivePath, effectivePath.satisfied, effectivePath.wireless, effectivePath.expensive {
            return .hotspot
        }
        return .connected(bars: rssi.map(NetworkDisplay.wifiBars(forRSSI:)))
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    private static func continuousSeconds() -> Double {
        let ticks = mach_continuous_time()
        guard timebase.numer > 0, timebase.denom > 0 else { return 0 }
        return Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    /// App + wired + compressed, the same parts Activity Monitor adds up for "Memory Used".
    static func readMemory() -> Usage? {
        let host = mach_host_self()
        guard host != 0 else { return nil }
        defer { mach_port_deallocate(mach_task_self_, host) }

        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 else { return nil }

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pages = max(0, Double(stats.internal_page_count) - Double(stats.purgeable_count)
            + Double(stats.wire_count) + Double(stats.compressor_page_count))
        return Usage(used: pages * Double(pageSize), total: Double(ProcessInfo.processInfo.physicalMemory))
    }
}

/// Each reader keeps its own previous sample, so separate users do not disturb each other.
final class CPULoad {
    private var lastTicks: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?

    func reset() { lastTicks = nil }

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
        defer { lastTicks = (user, system, idle, nice) }
        guard let last = lastTicks else { return nil }
        let dUser = UInt64(user &- last.user)
        let dSystem = UInt64(system &- last.system)
        let dIdle = UInt64(idle &- last.idle)
        let dNice = UInt64(nice &- last.nice)
        let dBusy = dUser + dSystem + dNice
        let dTotal = dBusy + dIdle
        guard dTotal > 0 else { return nil }
        return min(max(Double(dBusy) / Double(dTotal), 0), 1)
    }
}
