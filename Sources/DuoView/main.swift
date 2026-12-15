// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import AppKit
import Combine
import Dispatch
import SwiftUI

final class ColorEditingState: ObservableObject {
    @Published var activeKeyPath: WritableKeyPath<AppSettings, Color?>?
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let monitor = SystemMonitor()
    private let meter = ActivityMeter()
    private let iconView = StatusIconView()
    private let bluetooth = BluetoothAudio()
    private var flashTimer: Timer?
    private var launchTimer: Timer?
    private var flash: DeviceFlash?
    private var launch: LaunchAnimation?
    private var statusItem: NSStatusItem!
    private var subscription: AnyCancellable?
    private var settingsSubscription: AnyCancellable?
    private var colorKeyPath: WritableKeyPath<AppSettings, Color?>? {
        didSet { colorEditingState.activeKeyPath = colorKeyPath }
    }
    private let colorEditingState = ColorEditingState()
    private var colorPanelObserver: NSObjectProtocol?
    private var lastAccessibilitySummary: String?
    private var isShowingAbout = false
    private var lastShowCPU = AppSettings.shared.showCPU
    private var lastShowMemory = AppSettings.shared.showMemory
    private var lastShowHeavyApps = AppSettings.shared.showHeavyApps

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: StatusIcon.statusItemLength())
        statusItem.autosaveName = "DuoView"
        if let button = statusItem.button {
            button.image = nil
            button.setAccessibilityLabel("Duo View 状态")
            button.setAccessibilityValue("正在读取系统状态")
            button.setAccessibilityHelp("点按打开电池与能耗面板；在辅助功能操作中可选择“打开设置菜单”。")
            button.setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: "打开设置菜单") { [weak self] in
                    self?.openAccessibilitySettingsMenu() ?? false
                }
            ])
            iconView.setAccessibilityElement(false)
            iconView.frame = button.bounds
            iconView.autoresizingMask = [.width, .height]
            button.addSubview(iconView)
            button.target = self
            button.action = #selector(handleClick)
            // Left click opens the battery panel, right click (or two-finger tap) the settings panel.
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        meter.onChange = { [weak self] in self?.drawIcon(self?.monitor.snapshot ?? .init()) }

        subscription = monitor.$snapshot.sink { [weak self] snapshot in
            self?.drawIcon(snapshot)
        }
        settingsSubscription = AppSettings.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                let settings = AppSettings.shared
                if settings.showCPU != self.lastShowCPU || settings.showMemory != self.lastShowMemory {
                    self.lastShowCPU = settings.showCPU
                    self.lastShowMemory = settings.showMemory
                    self.meter.settingsDidChange()
                }
                if settings.showHeavyApps != self.lastShowHeavyApps {
                    self.lastShowHeavyApps = settings.showHeavyApps
                    if settings.showHeavyApps {
                        EnergyMonitor.shared.start()
                    } else {
                        EnergyMonitor.shared.stop()
                    }
                }
                self.drawIcon(self.monitor.snapshot)
            }
        if AppSettings.shared.showHeavyApps { EnergyMonitor.shared.start() }
        meter.startLiveUpdates()
        bluetooth.onConnect = { [weak self] symbol in self?.showConnected(symbol) }
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(self, selector: #selector(screenDidSleep),
                             name: NSWorkspace.screensDidSleepNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(screenDidWake),
                             name: NSWorkspace.screensDidWakeNotification, object: nil)
        colorPanelObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: NSColorPanel.shared,
            queue: .main
        ) { [weak self] _ in self?.stopPickingColor(hidePanel: false) }
        playLaunchAnimation()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AppSettings.shared.refreshLaunchAtLoginStatus()
    }

    @objc private func screenDidSleep() {
        meter.setPaused(true)
        monitor.setPaused(true)
    }

    @objc private func screenDidWake() {
        meter.setPaused(false)
        monitor.setPaused(false)
    }

    // MARK: - Menus & windows

    private func makeBatteryMenu() -> NSMenu {
        let view = BatteryPanelView(snapshot: monitor.snapshot) { [weak self] in
            self?.openBatterySettings()
        }
        return makeMenu(view, width: 200)
    }

    private func makeSettingsEntryMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item = NSMenuItem(title: "设置…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        item.target = self
        menu.addItem(item)
        menu.addItem(.separator())
        let about = NSMenuItem(title: "关于 Duo View", action: #selector(openAboutWindow), keyEquivalent: "")
        about.target = self
        menu.addItem(about)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 Duo View", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        return menu
    }

    @objc private func openSettingsWindow() {
        AppSettings.shared.refreshLaunchAtLoginStatus()
        if settingsWindowController == nil {
            var view = SettingsPanelView(colorEditingState: colorEditingState)
            view.onPickColor = { [weak self] keyPath in self?.pickColor(keyPath) }
            view.onResetColor = { [weak self] keyPath in self?.resetColor(keyPath) }
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Duo View 设置"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            let controller = NSWindowController(window: window)
            settingsWindowController = controller
        }
        settingsWindowController?.showWindow(nil)
        settingsWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openAboutWindow() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isShowingAbout else { return }
            self.isShowingAbout = true
            defer { self.isShowingAbout = false }
            let alert = NSAlert()
            alert.messageText = "Duo View"
            alert.informativeText = "菜单栏电池、Wi-Fi 与音量图标，附 CPU / 内存活动条。\n\nGitHub：https://github.com/payara-wy"
            alert.alertStyle = .informational
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    private func openBatterySettings() {
        Battery.openBatterySettings(hasBattery: monitor.snapshot.battery != nil)
        statusItem.menu?.cancelTracking()
    }

    /// Opens the matching menu. Menu presentation goes through `statusItem.menu`, so macOS
    /// positions it like any system menu bar menu — never flush against the screen edge.
    @objc private func handleClick() {
        guard statusItem.button != nil else { return }
        let event = NSApp.currentEvent
        let isRight = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        let menu = isRight ? makeSettingsEntryMenu() : makeBatteryMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func openAccessibilitySettingsMenu() -> Bool {
        guard statusItem.button != nil else { return false }
        let menu = makeSettingsEntryMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
        return true
    }

    private var settingsWindowController: NSWindowController?

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === settingsWindowController?.window else { return }
        stopPickingColor()
    }

    private func makeMenu<Root: View>(_ root: Root, width: CGFloat) -> NSMenu {
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 100)
        hosting.layoutSubtreeIfNeeded()
        let height = hosting.fittingSize.height
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let item = NSMenuItem()
        item.view = hosting
        let menu = NSMenu()
        menu.autoenablesItems = false // the custom-view item has no target, so keep it enabled
        menu.addItem(item)
        return menu
    }

    /// A color row tapped in the settings window: open the system color panel.
    func pickColor(_ keyPath: WritableKeyPath<AppSettings, Color?>) {
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        colorKeyPath = keyPath
        let settings = AppSettings.shared
        let color = settings[keyPath: keyPath] ?? AppSettings.defaultColor(for: keyPath)
        panel.showsAlpha = false
        panel.color = color.nsColor
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.isContinuous = true
        panel.makeKeyAndOrderFront(nil)
    }

    private func resetColor(_ keyPath: WritableKeyPath<AppSettings, Color?>) {
        AppSettings.shared.setColor(keyPath, to: nil)
        guard colorKeyPath == keyPath else { return }
        colorKeyPath = nil
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.color = AppSettings.defaultColor(for: keyPath).nsColor
    }

    private func stopPickingColor(hidePanel: Bool = true) {
        colorKeyPath = nil
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        if hidePanel { panel.orderOut(nil) }
    }

    @objc private func colorChanged(_ sender: NSColorPanel) {
        guard let keyPath = colorKeyPath else { return }
        AppSettings.shared.setColor(keyPath, to: Color(sender.color))
    }

    /// Assembles the icon part by part, in place.
    private func playLaunchAnimation() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        launch = LaunchAnimation(time: 0)
        meter.hideBars()
        drawIcon(monitor.snapshot)
        // Starts a moment later, once macOS has put the icon in its place.
        let start = ProcessInfo.processInfo.systemUptime + 0.3
        launchTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let t = ProcessInfo.processInfo.systemUptime - start
            if t < 0 { return }
            self.launch = t < LaunchAnimation.duration ? LaunchAnimation(time: t) : nil
            if t >= LaunchAnimation.cpuBarStart { self.meter.revealCPU() }
            if t >= LaunchAnimation.memoryBarStart { self.meter.revealMemory() }
            self.drawIcon(self.monitor.snapshot)
            if self.launch == nil {
                timer.invalidate()
                self.launchTimer = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        launchTimer = timer
    }

    private func drawIcon(_ snapshot: Snapshot) {
        let s = AppSettings.shared
        let reservedWidth = ActivityMeter.width(showCPU: s.showCPU, showMemory: s.showMemory)
        let length = StatusIcon.statusItemLength(reservedWidth: reservedWidth)
        if abs(statusItem.length - length) > 0.5 {
            statusItem.length = length
        }
        let tint = s.batteryTint(snapshot.battery)
        let volumeTint: NSColor? = snapshot.isBluetoothOutput
            ? s.bluetoothVolumeColor?.nsColor ?? AppSettings.defaultBluetoothVolumeColor.nsColor
            : s.volumeColor?.nsColor
        let bars = meter.displayState()
        iconView.update(snapshot: snapshot, tint: tint, volumeTint: volumeTint,
                        flash: flash, launch: launch,
                        cpu: bars.cpu.level, memory: bars.memory.level,
                        cpuVisible: bars.cpu.isVisible, memoryVisible: bars.memory.isVisible,
                        showCPU: s.showCPU, showMemory: s.showMemory,
                        cpuColor: s.cpuColor?.nsColor, memoryColor: s.memoryColor?.nsColor,
                        dimOpacity: CGFloat(s.dimOpacity),
                        volumeDisplayStyle: s.volumeDisplayStyle)
        let summary = StatusIcon.accessibilitySummary(snapshot: snapshot, cpu: meter.cpu,
                                                       memory: meter.memory, settings: s)
        if lastAccessibilitySummary != summary {
            lastAccessibilitySummary = summary
            statusItem.button?.setAccessibilityValue(summary)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopPickingColor(hidePanel: false)
        flashTimer?.invalidate()
        flashTimer = nil
        launchTimer?.invalidate()
        launchTimer = nil
        if let colorPanelObserver { NotificationCenter.default.removeObserver(colorPanelObserver) }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    /// Springs the device symbol in with a small bounce, holds it, then eases back to Wi-Fi.
    private func showConnected(_ symbol: String) {
        let settle = 0.8, leave = 2.1, end = 2.5
        let start = ProcessInfo.processInfo.systemUptime
        flashTimer?.invalidate()
        var isResting = false
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let t = ProcessInfo.processInfo.systemUptime - start
            if t >= end {
                timer.invalidate()
                self.flashTimer = nil
                self.flash = nil
            } else if t >= leave {
                let p = (t - leave) / (end - leave)
                let eased = p * p * p // starts slowly, then speeds away
                self.flash = DeviceFlash(symbol: symbol, amount: 1 - eased, scale: 1 - 0.5 * eased)
            } else if t >= settle {
                if isResting { return } // nothing changes during the hold
                isResting = true
                self.flash = DeviceFlash(symbol: symbol, amount: 1)
            } else {
                let spring = 1 - exp(-8 * t) * cos(13 * t)
                self.flash = DeviceFlash(symbol: symbol, amount: 1 - pow(1 - min(t / 0.25, 1), 3),
                                         scale: 0.3 + 0.7 * spring)
            }
            self.drawIcon(self.monitor.snapshot)
        }
        RunLoop.main.add(timer, forMode: .common)
        flashTimer = timer
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
