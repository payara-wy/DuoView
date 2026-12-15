// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import AppKit

/// Samples CPU and memory levels twice a second for the menu bar bars.
/// The bars are drawn alongside the circular icon in a single pass by `StatusIcon`.
final class ActivityMeter {
    static let barSize = CGSize(width: 4, height: 16)
    static let gap: CGFloat = 2
    static let leading: CGFloat = 4

    /// Space to leave free to the right of the round icon, honoring which bars are enabled.
    static func width() -> CGFloat {
        let s = AppSettings.shared
        guard s.showCPU || s.showMemory else { return 0 }
        var w = leading
        if s.showCPU { w += barSize.width }
        if s.showCPU && s.showMemory { w += gap }
        if s.showMemory { w += barSize.width }
        return w
    }

    private let cpuLoad = CPULoad()
    private var timer: Timer?
    private var isPaused = false
    private(set) var cpu = 0.0
    private(set) var memory = 0.0
    private var isCPURevealed = true
    private var isMemoryRevealed = true

    struct BarState: Equatable {
        let level: Double
        let isVisible: Bool
        static let hidden = BarState(level: 0, isVisible: false)
    }

    struct DisplayState: Equatable {
        let cpu: BarState
        let memory: BarState
    }

    /// Called whenever a visible level changes (a sample, a reveal, or a hide), so the icon redraws.
    var onChange: (() -> Void)?

    /// For the launch animation: the bars stay hidden until they are revealed.
    func hideBars() {
        isCPURevealed = false
        isMemoryRevealed = false
        onChange?()
    }

    func revealCPU() {
        guard !isCPURevealed else { return }
        isCPURevealed = true
        onChange?()
    }

    func revealMemory() {
        guard !isMemoryRevealed else { return }
        isMemoryRevealed = true
        onChange?()
    }

    /// The levels and visibility to draw, preserving real values during the launch animation.
    func displayState() -> DisplayState {
        DisplayState(
            cpu: BarState(level: cpu, isVisible: isCPURevealed),
            memory: BarState(level: memory, isVisible: isMemoryRevealed)
        )
    }

    func startLiveUpdates() {
        updateSamplingState()
    }

    /// Starts or stops the polling timer as the bar visibility settings change.
    func settingsDidChange() {
        let s = AppSettings.shared
        if !s.showCPU { cpu = 0; cpuLoad.reset() }
        if !s.showMemory { memory = 0 }
        updateSamplingState()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused {
            timer?.invalidate()
            timer = nil
        } else {
            updateSamplingState()
        }
    }

    private func updateSamplingState() {
        let s = AppSettings.shared
        guard s.showCPU || s.showMemory, !isPaused else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        sample()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.sample() }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func sample() {
        let s = AppSettings.shared
        var changed = false
        if s.showCPU, let c = cpuLoad.read(), abs(c - cpu) >= 0.03 || c == 0 || c == 1 { cpu = c; changed = true }
        if s.showMemory, let m = SystemMonitor.readMemory()?.fraction, abs(m - memory) >= 0.03 || m == 0 || m == 1 { memory = m; changed = true }
        if changed { onChange?() }
    }

    deinit { timer?.invalidate() }
}
