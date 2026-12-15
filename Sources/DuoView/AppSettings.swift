import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Persistent settings shared between the AppKit icon drawing and the SwiftUI panels.
/// Colors are stored as hex strings; nil means "follow the menu bar" (black in light, white in dark).
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// The ring is yellow while charging and green while plugged in but not charging, unless the user picks a color.
    static let defaultChargingColor = Color(red: 255 / 255, green: 149 / 255, blue: 0 / 255)
    static let defaultPluggedInColor = Color(red: 0 / 255, green: 249 / 255, blue: 0 / 255)
    static let defaultLowColor = Color(red: 255 / 255, green: 141 / 255, blue: 40 / 255)
    static let defaultCriticalColor = Color(red: 255 / 255, green: 59 / 255, blue: 48 / 255)
    static let defaultBluetoothVolumeColor = Color(red: 0 / 255, green: 122 / 255, blue: 255 / 255)

    /// What a color row shows and what "恢复默认" returns to.
    static func defaultColor(for keyPath: WritableKeyPath<AppSettings, Color?>) -> Color {
        switch keyPath {
        case \.batteryChargingColor: return defaultChargingColor
        case \.batteryPluggedInColor: return defaultPluggedInColor
        case \.batteryLowColor: return defaultLowColor
        case \.batteryCriticalColor: return defaultCriticalColor
        case \.bluetoothVolumeColor: return defaultBluetoothVolumeColor
        default: return .black
        }
    }

    @Published var showCPU: Bool {
        didSet { defaults.set(showCPU, forKey: Keys.showCPU) }
    }
    @Published var showMemory: Bool {
        didSet { defaults.set(showMemory, forKey: Keys.showMemory) }
    }
    /// Which sections the left-click battery panel shows.
    @Published var showPowerSource: Bool {
        didSet { defaults.set(showPowerSource, forKey: Keys.showPowerSource) }
    }
    @Published var showHeavyApps: Bool {
        didSet { defaults.set(showHeavyApps, forKey: Keys.showHeavyApps) }
    }
    /// Whether the app starts at login.
    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
            if launchAtLogin { try? SMAppService.mainApp.register() }
            else { try? SMAppService.mainApp.unregister() }
        }
    }

    /// Ring colors. nil = default (battery follows charge state, the rest follow the menu bar).
    @Published var batteryColor: Color? {
        didSet { defaults.set(hex(batteryColor), forKey: Keys.batteryColor) }
    }
    @Published var batteryChargingColor: Color? {
        didSet { defaults.set(hex(batteryChargingColor), forKey: Keys.batteryChargingColor) }
    }
    /// Color when plugged in but not charging (full, or paused by optimized charging).
    @Published var batteryPluggedInColor: Color? {
        didSet { defaults.set(hex(batteryPluggedInColor), forKey: Keys.batteryPluggedInColor) }
    }
    @Published var batteryLowColor: Color? {
        didSet { defaults.set(hex(batteryLowColor), forKey: Keys.batteryLowColor) }
    }
    /// Color at or below 20%, which takes precedence over the low-battery color.
    @Published var batteryCriticalColor: Color? {
        didSet { defaults.set(hex(batteryCriticalColor), forKey: Keys.batteryCriticalColor) }
    }
    @Published var volumeColor: Color? {
        didSet { defaults.set(hex(volumeColor), forKey: Keys.volumeColor) }
    }
    /// Volume dots while the output is a Bluetooth device.
    @Published var bluetoothVolumeColor: Color? {
        didSet { defaults.set(hex(bluetoothVolumeColor), forKey: Keys.bluetoothVolumeColor) }
    }
    @Published var cpuColor: Color? {
        didSet { defaults.set(hex(cpuColor), forKey: Keys.cpuColor) }
    }
    @Published var memoryColor: Color? {
        didSet { defaults.set(hex(memoryColor), forKey: Keys.memoryColor) }
    }

    private enum Keys {
        static let showCPU = "settings.showCPU"
        static let showMemory = "settings.showMemory"
        static let showPowerSource = "settings.showPowerSource"
        static let showHeavyApps = "settings.showHeavyApps"
        static let launchAtLogin = "settings.launchAtLogin"
        static let batteryColor = "settings.batteryColor"
        static let batteryChargingColor = "settings.batteryChargingColor"
        static let batteryPluggedInColor = "settings.batteryPluggedInColor"
        static let batteryLowColor = "settings.batteryLowColor"
        static let batteryCriticalColor = "settings.batteryCriticalColor"
        static let volumeColor = "settings.volumeColor"
        static let bluetoothVolumeColor = "settings.bluetoothVolumeColor"
        static let cpuColor = "settings.cpuColor"
        static let memoryColor = "settings.memoryColor"
    }

    private let defaults = UserDefaults.standard

    private init() {
        let d = defaults
        showCPU = d.object(forKey: Keys.showCPU) as? Bool ?? true
        showMemory = d.object(forKey: Keys.showMemory) as? Bool ?? true
        showPowerSource = d.object(forKey: Keys.showPowerSource) as? Bool ?? true
        showHeavyApps = d.object(forKey: Keys.showHeavyApps) as? Bool ?? true
        launchAtLogin = d.object(forKey: Keys.launchAtLogin) as? Bool ?? false
        batteryColor = Self.color(from: d.string(forKey: Keys.batteryColor))
        batteryChargingColor = Self.color(from: d.string(forKey: Keys.batteryChargingColor))
        batteryPluggedInColor = Self.color(from: d.string(forKey: Keys.batteryPluggedInColor))
        batteryLowColor = Self.color(from: d.string(forKey: Keys.batteryLowColor))
        batteryCriticalColor = Self.color(from: d.string(forKey: Keys.batteryCriticalColor))
        volumeColor = Self.color(from: d.string(forKey: Keys.volumeColor))
        bluetoothVolumeColor = Self.color(from: d.string(forKey: Keys.bluetoothVolumeColor))
        cpuColor = Self.color(from: d.string(forKey: Keys.cpuColor))
        memoryColor = Self.color(from: d.string(forKey: Keys.memoryColor))
        // Sync with the real login item, in case the user changed it in System Settings.
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// The ring tint, honoring the user's colors. Returns nil when the default black should be used.
    func batteryTint(_ battery: Battery?) -> NSColor? {
        switch battery?.state {
        case .charging: return batteryChargingColor?.nsColor ?? Self.defaultChargingColor.nsColor
        case .pluggedIn: return batteryPluggedInColor?.nsColor ?? Self.defaultPluggedInColor.nsColor
        case .onBattery:
            guard let battery else { return batteryColor?.nsColor }
            if battery.level <= 0.2 { return batteryCriticalColor?.nsColor ?? Self.defaultCriticalColor.nsColor }
            if battery.isLowPowerMode || battery.level <= 0.4 { return batteryLowColor?.nsColor ?? Self.defaultLowColor.nsColor }
            return batteryColor?.nsColor
        case nil: return batteryColor?.nsColor
        }
    }

    /// KeyPath-based writes; @State/@Binding macros aren't available under Command Line Tools,
    /// so the panel routes optional-color writes through here.
    func setColor(_ keyPath: WritableKeyPath<AppSettings, Color?>, to color: Color?) {
        switch keyPath {
        case \.batteryColor: batteryColor = color
        case \.batteryChargingColor: batteryChargingColor = color
        case \.batteryPluggedInColor: batteryPluggedInColor = color
        case \.batteryLowColor: batteryLowColor = color
        case \.batteryCriticalColor: batteryCriticalColor = color
        case \.volumeColor: volumeColor = color
        case \.bluetoothVolumeColor: bluetoothVolumeColor = color
        case \.cpuColor: cpuColor = color
        case \.memoryColor: memoryColor = color
        default: break
        }
    }

    // MARK: - Color <-> hex

    private func hex(_ color: Color?) -> String? {
        guard let color else { return nil }
        let c = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
        return String(format: "%02X%02X%02X",
                      Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    private static func color(from hex: String?) -> Color? {
        guard let hex, hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        return Color(red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}

extension Color {
    var nsColor: NSColor { NSColor(self) }
}
