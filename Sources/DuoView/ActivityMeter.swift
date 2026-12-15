import AppKit

/// Samples CPU and memory levels twice a second for the menu bar bars.
/// The bars themselves are drawn into the template icon (StatusIcon), so they get recolored
/// automatically to match the menu bar background like the rest of the icon.
final class ActivityMeter {
    private static let barSize = CGSize(width: 4, height: 17)
    private static let gap: CGFloat = 2.5
    private static let leading: CGFloat = 4

    /// Space to leave free to the right of the round icon, honoring which bars are enabled.
    static func width() -> CGFloat {
        let s = AppSettings.shared
        guard s.showCPU || s.showMemory else { return 0 }
        var w = leading
        if s.showCPU { w += barSize.width + gap }
        if s.showMemory { w += barSize.width + gap }
        return w
    }

    private let cpuLoad = CPULoad()
    private var timer: Timer?
    private(set) var cpu = 0.0
    private(set) var memory = 0.0
    private var isCPURevealed = true
    private var isMemoryRevealed = true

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

    /// The levels to draw, zero while a bar is not yet revealed.
    func drawableCPU() -> Double { isCPURevealed ? cpu : 0 }
    func drawableMemory() -> Double { isMemoryRevealed ? memory : 0 }

    func startLiveUpdates() {
        updateSamplingState()
    }

    /// Starts or stops the polling timer as the bar visibility settings change.
    func settingsDidChange() {
        updateSamplingState()
    }

    private func updateSamplingState() {
        let s = AppSettings.shared
        guard s.showCPU || s.showMemory else {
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
        if s.showCPU, let c = cpuLoad.read(), abs(c - cpu) >= 0.03 { cpu = c; changed = true }
        if s.showMemory, let m = SystemMonitor.readMemory()?.fraction, abs(m - memory) >= 0.03 { memory = m; changed = true }
        if changed { onChange?() }
    }

    deinit { timer?.invalidate() }
}
