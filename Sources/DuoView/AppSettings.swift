// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import AppKit
import Combine
import ServiceManagement
import SwiftUI

enum VolumeDisplayStyle: String, CaseIterable, Identifiable {
    case dots
    case arc

    var id: String { rawValue }
}

/// Persistent settings shared between the AppKit icon drawing and the SwiftUI panels.
/// Colors are stored as hex strings; nil means "follow the menu bar" (black in light, white in dark).
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// The ring is yellow while charging and green while plugged in but not charging, unless the user picks a color.
    static let defaultChargingColor = Color(red: 255 / 255, green: 149 / 255, blue: 0 / 255)
    static let defaultPluggedInColor = Color(red: 0 / 255, green: 249 / 255, blue: 0 / 255)
    static let defaultLowColor = Color(red: 255 / 255, green: 204 / 255, blue: 0 / 255)
    static let defaultCriticalColor = Color(red: 255 / 255, green: 59 / 255, blue: 48 / 255)
    static let defaultBluetoothVolumeColor = Color(red: 0 / 255, green: 122 / 255, blue: 255 / 255)

    static let defaultChargingNSColor = NSColor(srgbRed: 1, green: 149.0 / 255.0, blue: 0, alpha: 1)
    static let defaultPluggedInNSColor = NSColor(srgbRed: 0, green: 249.0 / 255.0, blue: 0, alpha: 1)
    static let defaultLowNSColor = NSColor(srgbRed: 1, green: 204.0 / 255.0, blue: 0, alpha: 1)
    static let defaultCriticalNSColor = NSColor(srgbRed: 1, green: 59.0 / 255.0, blue: 48.0 / 255.0, alpha: 1)
    static let defaultBluetoothVolumeNSColor = NSColor(srgbRed: 0, green: 122.0 / 255.0, blue: 1, alpha: 1)

    static let defaultDimOpacity: Double = 0.28
    static let dimOpacityRange: ClosedRange<Double> = 0.0 ... 0.80

    static func clampedDimOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return defaultDimOpacity }
        return min(max(value, dimOpacityRange.lowerBound), dimOpacityRange.upperBound)
    }

    /// Resolves to white in dark appearances and black in light appearances.
    private static let defaultMenuBarColor = Color(nsColor: NSColor(name: nil) { appearance in
        let darkNames: [NSAppearance.Name] = [
            .darkAqua, .vibrantDark,
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark
        ]
        let lightNames: [NSAppearance.Name] = [
            .aqua, .vibrantLight,
            .accessibilityHighContrastAqua, .accessibilityHighContrastVibrantLight
        ]
        let match = appearance.bestMatch(from: darkNames + lightNames)
        return (match.map { darkNames.contains($0) } ?? false) ? .white : .black
    })

    /// What a color row shows and what "恢复默认" returns to.
    static func defaultColor(for keyPath: WritableKeyPath<AppSettings, Color?>) -> Color {
        switch keyPath {
        case \.batteryChargingColor: return defaultChargingColor
        case \.batteryPluggedInColor: return defaultPluggedInColor
        case \.batteryLowColor: return defaultLowColor
        case \.batteryCriticalColor: return defaultCriticalColor
        case \.bluetoothVolumeColor: return defaultBluetoothVolumeColor
        default: return defaultMenuBarColor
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
    /// How the bottom volume indicator is drawn: four discrete dots or a continuous arc.
    @Published var volumeDisplayStyle: VolumeDisplayStyle {
        didSet { defaults.set(volumeDisplayStyle.rawValue, forKey: Keys.volumeDisplayStyle) }
    }
    /// Opacity for unfilled/inactive gray parts (0.0...0.80, default 0.28).
    @Published var dimOpacity: Double {
        didSet {
            let clamped = Self.clampedDimOpacity(dimOpacity)
            if clamped != dimOpacity {
                dimOpacity = clamped
                return
            }
            if abs(lastPersistedDimOpacity - clamped) >= 0.0001 {
                lastPersistedDimOpacity = clamped
                defaults.set(clamped, forKey: Keys.dimOpacity)
            }
        }
    }

    var isDefaultDimOpacity: Bool {
        abs(dimOpacity - Self.defaultDimOpacity) < 0.005
    }

    func resetDimOpacity() {
        dimOpacity = Self.defaultDimOpacity
    }
    /// Whether the app is registered to launch at login, mirrored from the system service.
    @Published private(set) var launchAtLogin: Bool
    /// User-visible explanation when the system refuses or requires approval.
    struct LaunchAtLoginNotice: Equatable {
        let message: String
        let canOpenSystemSettings: Bool
    }
    @Published private(set) var launchAtLoginNotice: LaunchAtLoginNotice?

    /// Ring colors. nil = default (battery follows charge state, the rest follow the menu bar).
    @Published var batteryColor: Color? {
        didSet { persistColor(batteryColor, forKey: Keys.batteryColor) }
    }
    @Published var batteryChargingColor: Color? {
        didSet { persistColor(batteryChargingColor, forKey: Keys.batteryChargingColor) }
    }
    /// Color when plugged in but not charging (full, or paused by optimized charging).
    @Published var batteryPluggedInColor: Color? {
        didSet { persistColor(batteryPluggedInColor, forKey: Keys.batteryPluggedInColor) }
    }
    @Published var batteryLowColor: Color? {
        didSet { persistColor(batteryLowColor, forKey: Keys.batteryLowColor) }
    }
    /// Color at or below 20%, which takes precedence over the low-battery color.
    @Published var batteryCriticalColor: Color? {
        didSet { persistColor(batteryCriticalColor, forKey: Keys.batteryCriticalColor) }
    }
    @Published var volumeColor: Color? {
        didSet { persistColor(volumeColor, forKey: Keys.volumeColor) }
    }
    /// Volume dots while the output is a Bluetooth device.
    @Published var bluetoothVolumeColor: Color? {
        didSet { persistColor(bluetoothVolumeColor, forKey: Keys.bluetoothVolumeColor) }
    }
    @Published var cpuColor: Color? {
        didSet { persistColor(cpuColor, forKey: Keys.cpuColor) }
    }
    @Published var memoryColor: Color? {
        didSet { persistColor(memoryColor, forKey: Keys.memoryColor) }
    }

    private enum Keys {
        static let showCPU = "settings.showCPU"
        static let showMemory = "settings.showMemory"
        static let showPowerSource = "settings.showPowerSource"
        static let showHeavyApps = "settings.showHeavyApps"
        static let volumeDisplayStyle = "settings.volumeDisplayStyle"
        static let dimOpacity = "settings.dimOpacity"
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
    private var lastPersistedDimOpacity: Double
    private var lastPersistedHex: [String: String] = [:]
    private var isApplyingStoredColor = false
    private var nsColorCache: [String: NSColor] = [:]

    private init() {
        let d = defaults
        showCPU = d.object(forKey: Keys.showCPU) as? Bool ?? true
        showMemory = d.object(forKey: Keys.showMemory) as? Bool ?? true
        showPowerSource = d.object(forKey: Keys.showPowerSource) as? Bool ?? true
        showHeavyApps = d.object(forKey: Keys.showHeavyApps) as? Bool ?? true
        volumeDisplayStyle = d.string(forKey: Keys.volumeDisplayStyle)
            .flatMap(VolumeDisplayStyle.init(rawValue:)) ?? .dots
        let initialDimOpacity = (d.object(forKey: Keys.dimOpacity) as? Double)
            .map(Self.clampedDimOpacity) ?? Self.defaultDimOpacity
        dimOpacity = initialDimOpacity
        lastPersistedDimOpacity = initialDimOpacity
        isApplyingStoredColor = true
        batteryColor = Self.color(from: d.string(forKey: Keys.batteryColor))
        batteryChargingColor = Self.color(from: d.string(forKey: Keys.batteryChargingColor))
        batteryPluggedInColor = Self.color(from: d.string(forKey: Keys.batteryPluggedInColor))
        batteryLowColor = Self.color(from: d.string(forKey: Keys.batteryLowColor))
        batteryCriticalColor = Self.color(from: d.string(forKey: Keys.batteryCriticalColor))
        volumeColor = Self.color(from: d.string(forKey: Keys.volumeColor))
        bluetoothVolumeColor = Self.color(from: d.string(forKey: Keys.bluetoothVolumeColor))
        cpuColor = Self.color(from: d.string(forKey: Keys.cpuColor))
        memoryColor = Self.color(from: d.string(forKey: Keys.memoryColor))
        isApplyingStoredColor = false
        for key in Self.colorKeys {
            if let hex = d.string(forKey: key) { lastPersistedHex[key] = hex.uppercased() }
        }
        // Sync with the real login item, in case the user changed it in System Settings.
        let loginStatus = SMAppService.mainApp.status
        launchAtLogin = Self.isRegistered(loginStatus)
        launchAtLoginNotice = Self.launchAtLoginNotice(for: loginStatus, isUserAction: false)
        nsColorCache = [
            Keys.batteryColor: batteryColor?.nsColor,
            Keys.batteryChargingColor: batteryChargingColor?.nsColor,
            Keys.batteryPluggedInColor: batteryPluggedInColor?.nsColor,
            Keys.batteryLowColor: batteryLowColor?.nsColor,
            Keys.batteryCriticalColor: batteryCriticalColor?.nsColor,
            Keys.volumeColor: volumeColor?.nsColor,
            Keys.bluetoothVolumeColor: bluetoothVolumeColor?.nsColor,
            Keys.cpuColor: cpuColor?.nsColor,
            Keys.memoryColor: memoryColor?.nsColor
        ].compactMapValues { $0 }
    }

    /// Re-reads the real login-item state after System Settings or app activation.
    func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
        let enabled = Self.isRegistered(status)
        let notice = Self.launchAtLoginNotice(for: status, isUserAction: false)
        if launchAtLogin != enabled { launchAtLogin = enabled }
        if launchAtLoginNotice != notice { launchAtLoginNotice = notice }
    }

    /// Registers or unregisters the main app as a login item without leaving a stale toggle on failure.
    func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled && service.status != .requiresApproval {
                    try service.register()
                }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            let status = service.status
            launchAtLogin = Self.isRegistered(status)
            launchAtLoginNotice = Self.launchAtLoginNotice(for: status, isUserAction: true)
        } catch {
            let status = service.status
            launchAtLogin = Self.isRegistered(status)
            let nsError = error as NSError
            if nsError.domain == "SMAppServiceErrorDomain" && nsError.code == 1 {
                if enabled {
                    launchAtLoginNotice = LaunchAtLoginNotice(
                        message: "系统拒绝了开机自启动请求，请确认应用位于“应用程序”目录，并在“系统设置 › 通用 › 登录项”中允许 Duo View。",
                        canOpenSystemSettings: true
                    )
                } else {
                    launchAtLoginNotice = LaunchAtLoginNotice(
                        message: "系统拒绝了关闭开机自启动请求，请在“系统设置 › 通用 › 登录项”中手动关闭或移除 Duo View。",
                        canOpenSystemSettings: true
                    )
                }
            } else {
                launchAtLoginNotice = LaunchAtLoginNotice(
                    message: "无法更新开机自启动：\(error.localizedDescription)",
                    canOpenSystemSettings: false
                )
            }
        }
    }

    private static func launchAtLoginNotice(for status: SMAppService.Status,
                                             isUserAction: Bool) -> LaunchAtLoginNotice? {
        switch status {
        case .enabled, .notRegistered:
            return nil
        case .requiresApproval:
            return LaunchAtLoginNotice(
                message: "请在“系统设置 › 通用 › 登录项”中允许 Duo View。",
                canOpenSystemSettings: true
            )
        case .notFound:
            return isUserAction
                ? LaunchAtLoginNotice(message: "未找到 Duo View 的登录项服务。", canOpenSystemSettings: false)
                : nil
        @unknown default:
            return isUserAction
                ? LaunchAtLoginNotice(message: "无法读取开机自启动状态。", canOpenSystemSettings: false)
                : nil
        }
    }

    /// Opens the system Login Items pane when the user needs to approve the service.
    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static func followsMenuBarByDefault(_ keyPath: WritableKeyPath<AppSettings, Color?>) -> Bool {
        keyPath == \.batteryColor || keyPath == \.volumeColor
            || keyPath == \.cpuColor || keyPath == \.memoryColor
    }

    private static func isRegistered(_ status: SMAppService.Status) -> Bool {
        status == .enabled || status == .requiresApproval
    }

    /// A display value for accessibility summaries and the active color panel.
    func colorValue(for keyPath: WritableKeyPath<AppSettings, Color?>) -> Color {
        self[keyPath: keyPath] ?? Self.defaultColor(for: keyPath)
    }

    /// The ring tint, honoring the user's colors. Returns nil when the default black should be used.
    func batteryTint(_ battery: Battery?) -> NSColor? {
        switch battery?.state {
        case .charging: return nsColor(for: \.batteryChargingColor) ?? Self.defaultChargingNSColor
        case .pluggedIn: return nsColor(for: \.batteryPluggedInColor) ?? Self.defaultPluggedInNSColor
        case .onBattery:
            guard let battery else { return nsColor(for: \.batteryColor) }
            if battery.level <= 0.2 { return nsColor(for: \.batteryCriticalColor) ?? Self.defaultCriticalNSColor }
            if battery.isLowPowerMode || battery.level <= 0.4 { return nsColor(for: \.batteryLowColor) ?? Self.defaultLowNSColor }
            return nsColor(for: \.batteryColor)
        case nil: return nsColor(for: \.batteryColor)
        }
    }

    /// KeyPath-based writes; @State/@Binding macros aren't available under Command Line Tools,
    /// so the panel routes optional-color writes through here.
    private static let colorKeys: [String] = [
        Keys.batteryColor, Keys.batteryChargingColor, Keys.batteryPluggedInColor,
        Keys.batteryLowColor, Keys.batteryCriticalColor, Keys.volumeColor,
        Keys.bluetoothVolumeColor, Keys.cpuColor, Keys.memoryColor
    ]

    static func currentAppearance() -> NSAppearance {
        NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
    }

    private static func normalizeToSRGB(_ color: Color) -> (color: Color, hex: String)? {
        var resolved: NSColor?
        currentAppearance().performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB)
        }
        guard let c = resolved else { return nil }
        func channel(_ value: CGFloat) -> Int {
            guard value.isFinite else { return 0 }
            return Int((min(max(value, 0), 1) * 255).rounded())
        }
        let r = channel(c.redComponent), g = channel(c.greenComponent), b = channel(c.blueComponent)
        let hex = String(format: "%02X%02X%02X", r, g, b)
        let normalized = Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
        return (normalized, hex)
    }

    func nsColor(for keyPath: WritableKeyPath<AppSettings, Color?>) -> NSColor? {
        guard let key = key(for: keyPath) else { return nil }
        return nsColorCache[key]
    }

    private func key(for keyPath: WritableKeyPath<AppSettings, Color?>) -> String? {
        switch keyPath {
        case \.batteryColor: return Keys.batteryColor
        case \.batteryChargingColor: return Keys.batteryChargingColor
        case \.batteryPluggedInColor: return Keys.batteryPluggedInColor
        case \.batteryLowColor: return Keys.batteryLowColor
        case \.batteryCriticalColor: return Keys.batteryCriticalColor
        case \.volumeColor: return Keys.volumeColor
        case \.bluetoothVolumeColor: return Keys.bluetoothVolumeColor
        case \.cpuColor: return Keys.cpuColor
        case \.memoryColor: return Keys.memoryColor
        default: return nil
        }
    }

    func setColor(_ keyPath: WritableKeyPath<AppSettings, Color?>, to color: Color?) {
        guard let key = key(for: keyPath) else { return }
        let normalized: Color?
        if let color {
            guard let converted = Self.normalizeToSRGB(color) else { return }
            normalized = converted.color
            if lastPersistedHex[key] == converted.hex,
               self[keyPath: keyPath] != nil { return }
            lastPersistedHex[key] = converted.hex
            defaults.set(converted.hex, forKey: key)
        } else {
            normalized = nil
            if lastPersistedHex[key] == nil, self[keyPath: keyPath] == nil { return }
            lastPersistedHex[key] = nil
            defaults.removeObject(forKey: key)
        }
        isApplyingStoredColor = true
        if let normalized {
            nsColorCache[key] = normalized.nsColor
        } else {
            nsColorCache[key] = nil
        }
        switch keyPath {
        case \.batteryColor: batteryColor = normalized
        case \.batteryChargingColor: batteryChargingColor = normalized
        case \.batteryPluggedInColor: batteryPluggedInColor = normalized
        case \.batteryLowColor: batteryLowColor = normalized
        case \.batteryCriticalColor: batteryCriticalColor = normalized
        case \.volumeColor: volumeColor = normalized
        case \.bluetoothVolumeColor: bluetoothVolumeColor = normalized
        case \.cpuColor: cpuColor = normalized
        case \.memoryColor: memoryColor = normalized
        default: break
        }
        isApplyingStoredColor = false
    }

    // MARK: - Color <-> hex

    private func persistColor(_ color: Color?, forKey key: String) {
        if isApplyingStoredColor { return }
        guard let color else {
            lastPersistedHex[key] = nil
            nsColorCache[key] = nil
            defaults.removeObject(forKey: key)
            return
        }
        guard let normalized = Self.normalizeToSRGB(color) else { return }
        nsColorCache[key] = normalized.color.nsColor
        guard lastPersistedHex[key] != normalized.hex else { return }
        lastPersistedHex[key] = normalized.hex
        defaults.set(normalized.hex, forKey: key)
    }

    private static func color(from hex: String?) -> Color? {
        guard let hex, hex.count == 6, hex.allSatisfy(\.isHexDigit),
              let value = UInt32(hex, radix: 16) else { return nil }
        return Color(red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}

extension Color {
    var nsColor: NSColor {
        var result = NSColor(self)
        AppSettings.currentAppearance().performAsCurrentDrawingAppearance {
            result = NSColor(self).usingColorSpace(.sRGB) ?? NSColor(self)
        }
        return result
    }
}
