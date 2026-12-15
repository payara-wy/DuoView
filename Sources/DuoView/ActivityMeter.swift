// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import AppKit
import Dispatch

/// Samples CPU and memory levels twice a second for the menu bar bars.
/// The bars are drawn alongside the circular icon in a single pass by `StatusIcon`.
final class ActivityMeter {
    static let barSize = CGSize(width: 4, height: 16)
    static let gap: CGFloat = 2
    static let leading: CGFloat = 4

    /// Space to leave free to the right of the round icon, honoring which bars are enabled.
    static func width(showCPU: Bool? = nil, showMemory: Bool? = nil) -> CGFloat {
        let s = AppSettings.shared
        let cpu = showCPU ?? s.showCPU
        let memory = showMemory ?? s.showMemory
        guard cpu || memory else { return 0 }
        var w = leading
        if cpu { w += barSize.width }
        if cpu && memory { w += gap }
        if memory { w += barSize.width }
        return w
    }

    private let cpuLoad = CPULoad()
    private let sampleQueue = DispatchQueue(label: "DuoView.ActivityMeter", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var isPaused = false
    private var sampleCPU = true
    private var sampleMemory = true
    private var generation: UInt64 = 0
    private var queueGeneration: UInt64 = 0
    private var forceNextCPUUpdate = false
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
        generation &+= 1
        if !s.showCPU { cpu = 0 }
        if !s.showMemory { memory = 0 }
        updateSamplingState()
    }

    func setPaused(_ paused: Bool) {
        generation &+= 1
        isPaused = paused
        if paused {
            stopTimer()
            if cpu != 0 {
                cpu = 0
                onChange?()
            }
            updateSamplingState()
        } else {
            forceNextCPUUpdate = true
            updateSamplingState()
        }
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func updateSamplingState() {
        let s = AppSettings.shared
        let showCPU = s.showCPU
        let showMemory = s.showMemory
        let currentGeneration = generation
        let shouldSample = (showCPU || showMemory) && !isPaused
        let paused = isPaused
        if !shouldSample {
            stopTimer()
        }
        sampleQueue.async { [weak self] in
            guard let self else { return }
            self.queueGeneration = currentGeneration
            self.sampleCPU = showCPU
            self.sampleMemory = showMemory
            if !showCPU || paused { self.cpuLoad.reset() }
        }
        guard shouldSample else { return }
        if timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: sampleQueue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(500), leeway: .milliseconds(150))
            timer.setEventHandler { [weak self] in self?.sampleOnQueue() }
            timer.resume()
            self.timer = timer
        }
    }

    private func sampleOnQueue() {
        let gen = queueGeneration
        let cpuValue = sampleCPU ? cpuLoad.read() : nil
        let memoryValue = sampleMemory ? SystemMonitor.readMemory()?.fraction : nil
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isPaused, gen == self.generation else { return }
            let s = AppSettings.shared
            var changed = false
            if s.showCPU, let c = cpuValue,
               (self.forceNextCPUUpdate || (c != self.cpu &&
                   (abs(c - self.cpu) >= 0.03 || c == 0 || c == 1))) {
                self.forceNextCPUUpdate = false
                self.cpu = c
                changed = true
            }
            if s.showMemory, let m = memoryValue, m != self.memory,
               (abs(m - self.memory) >= 0.03 || m == 0 || m == 1) {
                self.memory = m
                changed = true
            }
            if changed { self.onChange?() }
        }
    }

    deinit {
        timer?.cancel()
    }
}
