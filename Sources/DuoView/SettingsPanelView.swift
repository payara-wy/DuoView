// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import SwiftUI

/// The right-click settings panel: which sections the left-click panel shows,
/// CPU/memory bar visibility, and the icon colors (default: follow the menu bar).
struct SettingsPanelView: View {
    @ObservedObject var settings = AppSettings.shared
    /// Set by the AppDelegate so the row can ask it to open the system color panel.
    var onPickColor: ((WritableKeyPath<AppSettings, Color?>) -> Void)?
    /// Set by the AppDelegate so resetting a color can detach the shared color panel.
    var onResetColor: ((WritableKeyPath<AppSettings, Color?>) -> Void)?

    @ObservedObject var colorEditingState: ColorEditingState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                launchSection
                Divider()
                panelContentSection
                Divider()
                barsSection
                Divider()
                volumeSection
                Divider()
                colorsSection
            }
        }
        .frame(width: 300, height: 560)
    }

    // MARK: - Left-click content

    private var panelContentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("弹窗内容").font(.headline).foregroundStyle(.secondary)
            toggle("电源方式", $settings.showPowerSource)
            toggle("大量能耗 App", $settings.showHeavyApps)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    // MARK: - Bars

    private var barsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("图标条").font(.headline).foregroundStyle(.secondary)
            toggle("显示 CPU 条", $settings.showCPU)
            toggle("显示内存条", $settings.showMemory)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    // MARK: - Volume style

    private var volumeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("音量指示样式").font(.headline).foregroundStyle(.secondary)
            Picker("音量指示样式", selection: $settings.volumeDisplayStyle) {
                Text("四个点").tag(VolumeDisplayStyle.dots)
                Text("圆弧条").tag(VolumeDisplayStyle.arc)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text("选择底部显示为四个离散点还是连续圆弧条。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    // MARK: - Launch at login

    private var launchSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("启动").font(.headline).foregroundStyle(.secondary)
            toggle("开机自启动", Binding(
                get: { settings.launchAtLogin },
                set: { settings.setLaunchAtLogin($0) }
            ))
            if let notice = settings.launchAtLoginNotice {
                Text(notice.message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                if notice.canOpenSystemSettings {
                    Button("打开登录项设置") {
                        AppSettings.openLoginItemsSettings()
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    // MARK: - Colors

    private var colorsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("色彩").font(.headline).foregroundStyle(.secondary)
            colorRow("电池", keyPath: \.batteryColor)
            colorRow("电量<=20%", keyPath: \.batteryCriticalColor, indent: true)
            colorRow("低电量模式或电量<=40%", keyPath: \.batteryLowColor, indent: true)
            colorHeader("电源适配器")
            colorRow("优化充电或仅供电", keyPath: \.batteryPluggedInColor, indent: true)
            colorRow("充电中", keyPath: \.batteryChargingColor, indent: true)
            colorHeader("音量")
            colorRow("系统音量", keyPath: \.volumeColor, indent: true)
            colorRow("蓝牙音量", keyPath: \.bluetoothVolumeColor, indent: true)
            colorRow("CPU", keyPath: \.cpuColor)
            colorRow("内存", keyPath: \.memoryColor)
            dimOpacityControl
                .padding(.top, 8)
            Text("注：未自定义时跟随菜单栏；自定义颜色按所选颜色显示，深色模式下低对比颜色可能不易辨认。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var dimOpacityControl: some View {
        let percent = Int((settings.dimOpacity * 100).rounded())
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("未满部分透明度")
                Spacer()
                if !settings.isDefaultDimOpacity {
                    Button {
                        settings.resetDimOpacity()
                    } label: {
                        Image(systemName: "arrow.counterclockwise").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("恢复默认（28%）")
                    .accessibilityLabel("恢复未满部分默认透明度")
                }
                Text("\(percent)%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: 34, alignment: .trailing)
            }
            Slider(
                value: Binding(
                    get: { settings.dimOpacity },
                    set: {
                        let next = ($0 * 100).rounded() / 100
                        if next != settings.dimOpacity {
                            settings.dimOpacity = next
                        }
                    }
                ),
                in: AppSettings.dimOpacityRange
            )
                .controlSize(.small)
                .accessibilityLabel("未满部分透明度")
                .accessibilityValue("\(percent)%")
        }
    }

    private func toggle(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: value)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func colorHeader(_ title: String) -> some View {
        Text(title).padding(.vertical, 4).padding(.top, 2)
    }

    private func colorDescription(for keyPath: WritableKeyPath<AppSettings, Color?>) -> String {
        guard settings[keyPath: keyPath] == nil else { return "自定义颜色" }
        return AppSettings.followsMenuBarByDefault(keyPath) ? "跟随菜单栏" : "默认颜色"
    }

    private func colorRow(_ title: String, keyPath: WritableKeyPath<AppSettings, Color?>,
                          indent: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(indent ? .secondary : .primary)
            Spacer()
            if settings[keyPath: keyPath] != nil {
                Button {
                    if let onResetColor {
                        onResetColor(keyPath)
                    } else {
                        settings.setColor(keyPath, to: nil)
                    }
                } label: {
                    Image(systemName: "arrow.counterclockwise").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("恢复默认")
                .accessibilityLabel("恢复「\(title)」默认颜色")
            }
            // A swatch showing the current color; tapping it opens the system color panel.
            Button {
                onPickColor?(keyPath)
            } label: {
                let color = settings[keyPath: keyPath] ?? AppSettings.defaultColor(for: keyPath)
                let isActive = colorEditingState.activeKeyPath == keyPath
                RoundedRectangle(cornerRadius: 5)
                    .fill(color)
                    .frame(width: 26, height: 18)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(isActive ? Color.accentColor : Color(nsColor: .quaternaryLabelColor),
                                          lineWidth: isActive ? 2 : 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title)颜色")
            .accessibilityValue(colorDescription(for: keyPath))
            .help(colorDescription(for: keyPath))
            .accessibilityAddTraits(colorEditingState.activeKeyPath == keyPath ? .isSelected : [])
        }
        .padding(.leading, indent ? 14 : 0)
        .padding(.vertical, 4)
    }
}
