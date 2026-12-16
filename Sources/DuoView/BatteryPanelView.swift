// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import AppKit
import SwiftUI

/// The left-click battery & energy panel, styled like the system battery menu (Liquid Glass).
/// Receives a frozen snapshot at build time so the open menu never changes until the next click.
struct BatteryPanelView: View {
    static let panelWidth: CGFloat = 220

    let snapshot: Snapshot
    private let heavyApps: [EnergyMonitor.AppUsage]
    private let showPowerSource: Bool
    private let showHeavyApps: Bool

    init(snapshot: Snapshot) {
        let settings = AppSettings.shared
        self.snapshot = snapshot
        self.showPowerSource = settings.showPowerSource
        self.showHeavyApps = settings.showHeavyApps
        self.heavyApps = settings.showHeavyApps ? EnergyMonitor.shared.heavyApps(limit: 6) : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showPowerSource {
                powerRow
                Divider()
            }
            if showHeavyApps {
                heavyAppsSection
                Divider()
            }
        }
        .padding(.bottom, 2)
        .frame(width: Self.panelWidth)
    }

    private var powerRow: some View {
        HStack(spacing: 8) {
            Text("电源：\(powerSourceText)")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 7)
    }

    private var powerSourceText: String {
        let base: String
        let isLowPower: Bool
        if let battery = snapshot.battery {
            base = battery.state == .onBattery ? "电池" : "电源适配器"
            isLowPower = battery.isLowPowerMode
        } else {
            base = "电源适配器"
            isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        return isLowPower ? "\(base)(低电量模式)" : base
    }

    private var heavyAppsSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("使用大量能耗").font(.headline).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.bottom, 1)
            if heavyApps.isEmpty {
                Text("无高能耗应用").foregroundStyle(.secondary)
                    .padding(.horizontal, 16).padding(.vertical, 3)
            } else {
                ForEach(heavyApps, id: \.pid) { app in
                    HStack(spacing: 10) {
                        AppIcon(pid: app.pid).accessibilityHidden(true)
                        Text(app.name).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 2)
                }
            }
        }
        .padding(.vertical, 8)
    }
}

/// A small icon for a running app, drawn from its icon service.
struct AppIcon: View {
    let pid: pid_t
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    var body: some View {
        let image = Self.load(pid: pid)
        return Group {
            if let image { Image(nsImage: image).resizable().frame(width: 18, height: 18) }
            else { RoundedRectangle(cornerRadius: 4).frame(width: 18, height: 18).foregroundStyle(.quaternary) }
        }
    }

    private static func load(pid: pid_t) -> NSImage? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        guard let launchDate = app.launchDate else { return app.icon }
        let key = "\(pid)-\(launchDate.timeIntervalSince1970)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let icon = app.icon else { return nil }
        cache.setObject(icon, forKey: key)
        return icon
    }
}
