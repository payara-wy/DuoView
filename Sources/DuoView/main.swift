// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import AppKit
import CoreGraphics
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
    private var flashTimer: DispatchSourceTimer?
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
    private var aboutWindowController: NSWindowController?
    private enum SleepReason: Hashable { case screen, system, session }
    private var sleepReasons: Set<SleepReason> = []
    private var isSuspended: Bool { !sleepReasons.isEmpty }
    private var lastShowCPU = AppSettings.shared.showCPU
    private var lastShowMemory = AppSettings.shared.showMemory
    private var lastShowHeavyApps = AppSettings.shared.showHeavyApps
    private var lastBatteryState: Battery.State?

    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Duo View", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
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
            guard let self else { return }
            if let state = snapshot.battery?.state {
                if self.lastBatteryState == .onBattery, state != .onBattery {
                    self.playLaunchAnimation()
                }
                self.lastBatteryState = state
            }
            self.drawIcon(snapshot)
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
        wsCenter.addObserver(self, selector: #selector(systemWillSleep),
                             name: NSWorkspace.willSleepNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(systemDidWake),
                             name: NSWorkspace.didWakeNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(sessionDidResign),
                             name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(sessionDidBecomeActive),
                             name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        playLaunchAnimation()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        ensureAwakeOnInteraction()
        AppSettings.shared.refreshLaunchAtLoginStatus()
    }

    @objc private func screenDidSleep() { updateSleepReason(.screen, active: true) }
    @objc private func screenDidWake() { updateSleepReason(.screen, active: false) }
    @objc private func systemWillSleep() { updateSleepReason(.system, active: true) }
    @objc private func systemDidWake() {
        let wasSuspended = isSuspended
        sleepReasons.remove(.system)
        if CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
            sleepReasons.remove(.screen)
        } else {
            recheckScreenWake(after: 1.5)
            recheckScreenWake(after: 4.0)
        }
        if isSuspended != wasSuspended { applySuspensionState() }
    }

    private func recheckScreenWake(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.sleepReasons.contains(.screen),
                  CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
            self.updateSleepReason(.screen, active: false)
        }
    }

    private func ensureAwakeOnInteraction() {
        guard isSuspended, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        let wasSuspended = isSuspended
        sleepReasons.removeAll()
        if isSuspended != wasSuspended {
            applySuspensionState()
        }
    }
    @objc private func sessionDidResign() { updateSleepReason(.session, active: true) }
    @objc private func sessionDidBecomeActive() { updateSleepReason(.session, active: false) }

    private func updateSleepReason(_ reason: SleepReason, active: Bool) {
        let wasSuspended = isSuspended
        if active { sleepReasons.insert(reason) } else { sleepReasons.remove(reason) }
        guard isSuspended != wasSuspended else { return }
        applySuspensionState()
    }

    private func applySuspensionState() {
        if isSuspended {
            cancelAnimationsForSleep()
        }
        meter.setPaused(isSuspended)
        monitor.setPaused(isSuspended)
        EnergyMonitor.shared.setPaused(isSuspended)
        bluetooth.setPaused(isSuspended)
    }

    private func cancelAnimationsForSleep() {
        flashTimer?.cancel()
        flashTimer = nil
        flash = nil
        if launchTimer != nil || launch != nil {
            launchTimer?.invalidate()
            launchTimer = nil
            launch = nil
            meter.revealCPU()
            meter.revealMemory()
        }
        drawIcon(monitor.snapshot)
    }

    // MARK: - Menus & windows

    private func makeBatteryMenu() -> NSMenu {
        let settings = AppSettings.shared
        let menu: NSMenu
        if settings.showPowerSource || settings.showHeavyApps {
            let view = BatteryPanelView(snapshot: monitor.snapshot)
            menu = makeMenu(view, width: BatteryPanelView.panelWidth)
        } else {
            menu = NSMenu()
            menu.autoenablesItems = false
        }
        let item = NSMenuItem(title: monitor.snapshot.battery == nil ? "系统电源设置…" : "电池设置…",
                              action: #selector(openBatterySettings), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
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
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            AppSettings.shared.refreshLaunchAtLoginStatus()
            if self.settingsWindowController == nil {
                var view = SettingsPanelView(colorEditingState: self.colorEditingState)
                view.onPickColor = { [weak self] keyPath in self?.pickColor(keyPath) }
                view.onResetColor = { [weak self] keyPath in self?.resetColor(keyPath) }
                let hosting = NSHostingController(rootView: view)
                let window = NSWindow(contentViewController: hosting)
                window.title = "Duo View 设置"
                window.styleMask = [.titled, .closable, .miniaturizable]
                window.isReleasedWhenClosed = false
                window.delegate = self
                window.center()
                window.setFrameAutosaveName("DuoViewSettingsWindow")
                self.settingsWindowController = NSWindowController(window: window)
            }
            NSApp.activate(ignoringOtherApps: true)
            self.settingsWindowController?.showWindow(nil)
            self.settingsWindowController?.window?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func openAboutWindow() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.aboutWindowController == nil {
                let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 90))
                text.isEditable = false
                text.drawsBackground = false
                text.textContainerInset = NSSize(width: 12, height: 14)
                let attr = NSMutableAttributedString(
                    string: "菜单栏电池、Wi-Fi 与音量图标，附 CPU / 内存活动条。\n\nGitHub：https://github.com/payara-wy",
                    attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                                 .foregroundColor: NSColor.labelColor]
                )
                let range = (attr.string as NSString).range(of: "https://github.com/payara-wy")
                if let url = URL(string: "https://github.com/payara-wy") {
                    attr.addAttribute(.link, value: url, range: range)
                }
                text.textStorage?.setAttributedString(attr)
                text.alignment = .center
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 110),
                                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
                window.title = "关于 Duo View"
                window.contentView = text
                window.isReleasedWhenClosed = false
                window.center()
                self.aboutWindowController = NSWindowController(window: window)
            }
            self.aboutWindowController?.showWindow(nil)
            self.aboutWindowController?.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc private func openBatterySettings() {
        Battery.openBatterySettings(hasBattery: monitor.snapshot.battery != nil)
        statusItem.menu?.cancelTracking()
    }

    /// Opens the matching menu. Menu presentation goes through `statusItem.menu`, so macOS
    /// positions it like any system menu bar menu — never flush against the screen edge.
    @objc private func handleClick() {
        guard statusItem.button != nil else { return }
        ensureAwakeOnInteraction()
        let event = NSApp.currentEvent
        let isCurrentButtonEvent = event?.window === statusItem.button?.window
        let isRight = isCurrentButtonEvent && (
            event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        )
        let menu = isRight ? makeSettingsEntryMenu() : makeBatteryMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func openAccessibilitySettingsMenu() -> Bool {
        guard statusItem.button != nil else { return false }
        ensureAwakeOnInteraction()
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

    func windowWillMiniaturize(_ notification: Notification) {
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
        if colorPanelObserver == nil {
            let panel = NSColorPanel.shared
            colorPanelObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: panel,
                queue: .main
            ) { [weak self] _ in self?.stopPickingColor(hidePanel: false) }
        }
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
        stopPickingColor(hidePanel: true)
    }

    private func stopPickingColor(hidePanel: Bool = true) {
        colorKeyPath = nil
        guard NSColorPanel.sharedColorPanelExists else { return }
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
        guard !isSuspended, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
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
            ? s.nsColor(for: \.bluetoothVolumeColor) ?? AppSettings.defaultBluetoothVolumeNSColor
            : s.nsColor(for: \.volumeColor)
        let bars = meter.displayState()
        iconView.update(snapshot: snapshot, tint: tint, volumeTint: volumeTint,
                        flash: flash, launch: launch,
                        cpu: bars.cpu.level, memory: bars.memory.level,
                        cpuVisible: bars.cpu.isVisible, memoryVisible: bars.memory.isVisible,
                        showCPU: s.showCPU, showMemory: s.showMemory,
                        cpuColor: s.nsColor(for: \.cpuColor), memoryColor: s.nsColor(for: \.memoryColor),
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
        monitor.stop()
        stopPickingColor(hidePanel: false)
        flashTimer?.cancel()
        flashTimer = nil
        launchTimer?.invalidate()
        launchTimer = nil
        if let colorPanelObserver { NotificationCenter.default.removeObserver(colorPanelObserver) }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    /// Springs the device symbol in with a small bounce, holds it, then eases back to Wi-Fi.
    private func showConnected(_ symbol: String) {
        guard !isSuspended else { return }
        flashTimer?.cancel()
        flashTimer = nil

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            flash = DeviceFlash(symbol: symbol, amount: 1)
            drawIcon(monitor.snapshot)
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 1.5, leeway: .milliseconds(20))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.flashTimer?.cancel()
                self.flashTimer = nil
                self.flash = nil
                self.drawIcon(self.monitor.snapshot)
            }
            flashTimer = timer
            timer.resume()
            return
        }

        let settle = 0.8, leave = 2.1, end = 2.5
        let frameInterval: DispatchTimeInterval = .nanoseconds(16_666_667)
        let start = ProcessInfo.processInfo.systemUptime
        var isResting = false

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: frameInterval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self, weak timer] in
            guard let self, let timer else { return }
            let t = ProcessInfo.processInfo.systemUptime - start
            if t >= end {
                timer.cancel()
                self.flashTimer = nil
                self.flash = nil
            } else if t >= leave {
                if isResting {
                    isResting = false
                    timer.schedule(deadline: .now() + frameInterval, repeating: frameInterval, leeway: .milliseconds(2))
                }
                let p = (t - leave) / (end - leave)
                let eased = p * p * p
                self.flash = DeviceFlash(symbol: symbol, amount: 1 - eased, scale: 1 - 0.5 * eased)
            } else if t >= settle {
                let remaining = max(0.002, leave - t + 0.002)
                if !isResting {
                    isResting = true
                    self.flash = DeviceFlash(symbol: symbol, amount: 1)
                }
                timer.schedule(deadline: .now() + remaining, repeating: .never, leeway: .milliseconds(5))
            } else {
                let spring = 1 - exp(-8 * t) * cos(13 * t)
                self.flash = DeviceFlash(symbol: symbol, amount: 1 - pow(1 - min(t / 0.25, 1), 3),
                                         scale: 0.3 + 0.7 * spring)
            }
            self.drawIcon(self.monitor.snapshot)
        }
        flashTimer = timer
        timer.resume()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
