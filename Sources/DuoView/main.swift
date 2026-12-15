import AppKit
import Combine
import Dispatch
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let monitor = SystemMonitor()
    private let meter = ActivityMeter()
    private let colorOverlay = IconColorOverlayView()
    private let bluetooth = BluetoothAudio()
    private var flashTimer: Timer?
    private var flash: DeviceFlash?
    private var launch: LaunchAnimation?
    private var statusItem: NSStatusItem!
    private var subscription: AnyCancellable?
    private var settingsSubscription: AnyCancellable?
    private var colorKeyPath: WritableKeyPath<AppSettings, Color?>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "DuoView"
        if let button = statusItem.button {
            colorOverlay.frame = button.bounds
            colorOverlay.autoresizingMask = [.width, .height]
            button.addSubview(colorOverlay)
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
                self.meter.settingsDidChange()
                self.drawIcon(self.monitor.snapshot)
            }
        EnergyMonitor.shared.start()
        meter.startLiveUpdates()
        bluetooth.onConnect = { [weak self] symbol in self?.showConnected(symbol) }
        playLaunchAnimation()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AppSettings.shared.refreshLaunchAtLoginStatus()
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
            var view = SettingsPanelView()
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
        let alert = NSAlert()
        alert.messageText = "Duo View"
        alert.informativeText = "菜单栏电池、Wi-Fi 与音量图标，附 CPU / 内存活动条。\n\n原项目：Status Trio · 作者 lingyired\nhttps://github.com/lingyired/status-trio"
        alert.alertStyle = .informational
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func openBatterySettings() {
        Battery.openBatterySettings()
        statusItem.menu?.cancelTracking()
    }

    /// Opens the matching menu. Menu presentation goes through `statusItem.menu`, so macOS
    /// positions it like any system menu bar menu — never flush against the screen edge.
    @objc private func handleClick() {
        guard let event = NSApp.currentEvent, statusItem.button != nil else { return }
        let menu = event.type == .rightMouseUp ? makeSettingsEntryMenu() : makeBatteryMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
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
        colorKeyPath = keyPath
        let panel = NSColorPanel.shared
        let settings = AppSettings.shared
        let color = settings[keyPath: keyPath] ?? AppSettings.defaultColor(for: keyPath)
        panel.color = color.nsColor
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.makeKeyAndOrderFront(nil)
        panel.isContinuous = true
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
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let t = ProcessInfo.processInfo.systemUptime - start
            self.launch = t < LaunchAnimation.duration ? LaunchAnimation(time: max(t, 0)) : nil
            if t >= LaunchAnimation.cpuBarStart { self.meter.revealCPU() }
            if t >= LaunchAnimation.memoryBarStart { self.meter.revealMemory() }
            self.drawIcon(self.monitor.snapshot)
            if self.launch == nil { timer.invalidate() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func drawIcon(_ snapshot: Snapshot) {
        let s = AppSettings.shared
        statusItem.button?.image = StatusIcon.image(for: snapshot, flash: flash,
                                                    reservedWidth: ActivityMeter.width(),
                                                    launch: launch,
                                                    cpu: meter.drawableCPU(),
                                                    memory: meter.drawableMemory())
        let tint = s.batteryTint(snapshot.battery)
        let volumeTint: NSColor? = snapshot.isBluetoothOutput
            ? s.bluetoothVolumeColor?.nsColor ?? AppSettings.defaultBluetoothVolumeColor.nsColor
            : s.volumeColor?.nsColor
        colorOverlay.update(snapshot: snapshot, tint: tint, volumeTint: volumeTint,
                            flash: flash, launch: launch,
                            cpu: meter.drawableCPU(), memory: meter.drawableMemory(),
                            cpuColor: s.cpuColor?.nsColor, memoryColor: s.memoryColor?.nsColor)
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
