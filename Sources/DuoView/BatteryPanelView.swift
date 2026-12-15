import AppKit
import SwiftUI

/// The left-click battery & energy panel, styled like the system battery menu (Liquid Glass).
/// Receives a frozen snapshot at build time so the open menu never changes until the next click.
struct BatteryPanelView: View {
    let snapshot: Snapshot
    @ObservedObject var settings = AppSettings.shared

    private let energy = EnergyMonitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if settings.showPowerSource {
                powerRow
                Divider()
            }
            if settings.showHeavyApps {
                heavyAppsSection
                Divider()
            }
            batterySettingsButton
        }
        .padding(.bottom, 2)
        .frame(width: 200)
    }

    private var powerRow: some View {
        HStack(spacing: 8) {
            Text("电源：\(snapshot.battery?.isPluggedIn == true ? "电源适配器" : "电池")")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 5)
    }

    private var heavyAppsSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("使用大量能耗").font(.headline).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.bottom, 1)
            if heavyApps.isEmpty {
                Text("无高能耗应用").foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
            } else {
                ForEach(heavyApps, id: \.pid) { app in
                    HStack(spacing: 10) {
                        AppIcon(pid: app.pid)
                        Text(app.name).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 2)
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var heavyApps: [EnergyMonitor.AppUsage] {
        energy.heavyApps(limit: 6)
    }

    private var batterySettingsButton: some View {
        Button {
            Battery.openBatterySettings()
        } label: {
            HStack(spacing: 8) {
                Text("电池设置…")
                Spacer()
                Image(systemName: "chevron.right").font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .padding(.top, 2)
    }
}

/// A small icon for a running app, drawn from its icon service.
struct AppIcon: View {
    let pid: pid_t
    private static let cache = NSCache<NSNumber, NSImage>()

    var body: some View {
        let image = Self.cache.object(forKey: NSNumber(value: pid)) ?? Self.load(pid: pid)
        return Group {
            if let image { Image(nsImage: image).resizable().frame(width: 18, height: 18) }
            else { RoundedRectangle(cornerRadius: 4).frame(width: 18, height: 18).foregroundStyle(.quaternary) }
        }
    }

    private static func load(pid: pid_t) -> NSImage? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        if let icon = app.icon { cache.setObject(icon, forKey: NSNumber(value: pid)) }
        return app.icon
    }
}
