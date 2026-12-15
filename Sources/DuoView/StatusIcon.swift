import AppKit

/// A Bluetooth device shown in place of Wi-Fi; `amount` fades it in and out (0...1).
struct DeviceFlash {
    var symbol: String
    var amount: CGFloat
    var scale: CGFloat = 1
}

/// Ring = battery, center = network, bottom = volume (dots or arc).
///
/// The status button receives a *template* image: the system recolors its alpha mask to match the
/// actual menu bar background (wallpaper included), independent of the light/dark appearance.
/// Colored parts — the battery tint, Bluetooth volume dots, and the connected-device flash — are
/// drawn on top by `IconColorOverlayView`, because a template image flattens color.
enum StatusIcon {
    /// Size in the menu bar, in points. Change this to resize the whole icon.
    static let displaySize: CGFloat = 24
    /// The drawing code below uses a 20 x 20 grid.
    private static let side: CGFloat = 20
    private static let center = NSPoint(x: 10, y: 10)
    private static let radius: CGFloat = 8.7
    private static func numberFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .bold)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
    private static let dim: CGFloat = 0.28
    // NSBezierPath's arc API takes degrees, matching the original project's angles after flipping Y.
    private static let volumeArcStartAngle: CGFloat = 238.18
    private static let volumeArcEndAngle: CGFloat = 300.88
    private static let volumeArcLineWidth: CGFloat = 1.65

    /// A user color that is achromatic (black/white/gray) is drawn the way the template layer
    /// works: white on a dark menu bar, black on a light one — so e.g. a black color stays
    /// visible on a black bar. Real colors are drawn exactly as chosen, never adjusted.
    static func colorForBackground(_ color: NSColor, effectiveAppearance: NSAppearance) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return color }
        func clamp(_ value: CGFloat) -> CGFloat { value.isFinite ? min(max(value, 0), 1) : 0 }
        let red = clamp(rgb.redComponent)
        let green = clamp(rgb.greenComponent)
        let blue = clamp(rgb.blueComponent)
        let maxC = max(red, green, blue)
        let minC = min(red, green, blue)
        let saturation = maxC == 0 ? 0 : (maxC - minC) / maxC
        guard saturation < 0.1 else { return rgb } // a real color: draw it exactly
        let names: [NSAppearance.Name] = [.darkAqua, .aqua]
        let isDark = effectiveAppearance.bestMatch(from: names) == .darkAqua
        return isDark ? .white : .black
    }

    /// The adaptive layer: everything here is black, only its alpha shapes the mask.
    static func image(for s: Snapshot, flash: DeviceFlash? = nil, reservedWidth: CGFloat = 0,
                      launch: LaunchAnimation? = nil, cpu: Double = 0, memory: Double = 0) -> NSImage {
        let size = NSSize(width: displaySize + reservedWidth, height: displaySize)
        let image = NSImage(size: size, flipped: false) { _ in
            NSGraphicsContext.current?.cgContext.scaleBy(x: displaySize / side, y: displaySize / side)
            let ink: NSColor = .black
            drawBattery(s.battery, ink: ink, launch: launch)
            drawPower(s.battery, ink: ink, amount: launch?.power ?? 1)
            if let flash, let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                context.setAlpha(1 - flash.amount) // Wi-Fi fades out as the device appears
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                drawNetwork(s.network, ink: ink, launch: launch)
                context.endTransparencyLayer()
                context.restoreGState()
            } else {
                drawNetwork(s.network, ink: ink, launch: launch)
            }
            drawVolume(s.isMuted ? 0 : s.volume ?? 0, isMuted: s.isMuted,
                       ink: ink, launch: launch, fillOnly: false)
            drawBars(cpu: cpu, memory: memory, ink: ink)
            return true
        }
        image.isTemplate = true
        return image
    }

    private enum BarKind {
        case cpu
        case memory
    }

    private struct BarGeometry {
        let kind: BarKind
        let x: CGFloat
        let bottom: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    /// The bars sit just past the ring (grid x 20) with a 4pt leading, 4 x 17 units each.
    private static var barGeometries: [BarGeometry] {
        let s = AppSettings.shared
        let scale = side / displaySize // the 20 x 20 grid is scaled up to displaySize points
        let barWidth: CGFloat = 4 * scale
        let barHeight: CGFloat = 17 * scale
        let gap: CGFloat = 2.5 * scale
        let bottom = (side - barHeight) / 2 // fill grows up from the track's bottom edge
        var x = side + 4 * scale
        var result: [BarGeometry] = []
        if s.showCPU {
            result.append(BarGeometry(kind: .cpu, x: x, bottom: bottom, width: barWidth, height: barHeight))
            x += barWidth + gap
        }
        if s.showMemory {
            result.append(BarGeometry(kind: .memory, x: x, bottom: bottom, width: barWidth, height: barHeight))
        }
        return result
    }

    /// The CPU and memory bars to the right of the ring, drawn with alpha so they read as a
    /// filled bar over a lighter track, like the rest of the adaptive icon.
    private static func drawBars(cpu: Double, memory: Double, ink: NSColor) {
        for g in barGeometries {
            let level: Double
            switch g.kind {
            case .cpu: level = cpu
            case .memory: level = memory
            }
            let h = max(2 * g.width, g.height * CGFloat(min(max(level, 0), 1)))
            ink.withAlphaComponent(0.28).setFill()
            NSBezierPath(roundedRect: NSRect(x: g.x, y: g.bottom, width: g.width, height: g.height),
                         xRadius: 2 * g.width / 4, yRadius: 2 * g.width / 4).fill()
            ink.setFill()
            NSBezierPath(roundedRect: NSRect(x: g.x, y: g.bottom, width: g.width, height: h),
                         xRadius: 2 * g.width / 4, yRadius: 2 * g.width / 4).fill()
        }
    }

    /// Redraws the bar fills in their custom colors on the overlay, covering the adaptive fill.
    private static func drawBarColors(cpu: Double, memory: Double, cpuColor: NSColor?, memoryColor: NSColor?) {
        for g in barGeometries {
            let color: NSColor?
            let level: Double
            switch g.kind {
            case .cpu:
                color = cpuColor
                level = cpu
            case .memory:
                color = memoryColor
                level = memory
            }
            guard let color else { continue }
            let h = max(2 * g.width, g.height * CGFloat(min(max(level, 0), 1)))
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: g.x, y: g.bottom, width: g.width, height: h),
                         xRadius: 2 * g.width / 4, yRadius: 2 * g.width / 4).fill()
        }
    }

    private static func ring(_ fraction: CGFloat, _ color: NSColor) {
        guard fraction > 0 else { return }
        let start: CGFloat = 212, sweep: CGFloat = 244 // clockwise, open at the bottom
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: radius, startAngle: start,
                       endAngle: start - sweep * fraction, clockwise: true)
        path.lineWidth = 1.9
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    private static func drawBattery(_ battery: Battery?, ink: NSColor, launch: LaunchAnimation?) {
        ring(launch?.track ?? 1, ink.withAlphaComponent(dim))
        ring(CGFloat(battery?.level ?? 1) * (launch?.level ?? 1), ink) // no battery: a full ring
    }

    /// The bolt/plug (on power) or the percentage number (on battery) that opens the top gap.
    private static func powerGapWidth(_ battery: Battery) -> CGFloat {
        if battery.isCharging || battery.isPluggedIn { return 5.3 }
        let percent = Int((battery.level * 100).rounded())
        let font = numberFont(size: percent >= 100 ? 6.2 : 7.2)
        let number = NSAttributedString(string: "\(percent)", attributes: [.font: font, .kern: -0.2])
        return number.size().width
    }

    private static func halfGap(_ width: CGFloat, amount: CGFloat) -> CGFloat {
        min(amount, 1) * asin(min((width / 2 + 1) / radius, 1)) * 180 / .pi
    }

    /// Clears the top of the ring so the bolt/plug/percentage can sit there.
    private static func cutTopGap(_ halfGap: CGFloat) {
        NSGraphicsContext.current?.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .clear
        let gap = NSBezierPath()
        gap.appendArc(withCenter: center, radius: radius, startAngle: 90 - halfGap, endAngle: 90 + halfGap)
        gap.lineWidth = 3
        gap.stroke()
        NSGraphicsContext.current?.restoreGraphicsState()
    }

    /// Cuts a gap in the top of the ring: bolt = charging, plug = on power but not charging,
    /// percentage = running on battery.
    private static func drawPower(_ battery: Battery?, ink: NSColor, amount: CGFloat) {
        guard let battery, amount > 0 else { return }
        let onPower = battery.isCharging || battery.isPluggedIn
        let width = powerGapWidth(battery)
        cutTopGap(halfGap(width, amount: amount))

        NSGraphicsContext.current?.saveGraphicsState()
        defer { NSGraphicsContext.current?.restoreGraphicsState() }
        grow(around: NSPoint(x: center.x, y: 17), by: amount)
        guard onPower else {
            // Center the digits on the ring's stroke, kept inside the image.
            let percent = Int((battery.level * 100).rounded())
            let font = numberFont(size: percent >= 100 ? 6.2 : 7.2)
            let number = NSAttributedString(string: "\(percent)", attributes: [
                .font: font, .foregroundColor: ink, .kern: -0.2
            ])
            let baseline = side - font.capHeight - 0.7
            number.draw(at: NSPoint(x: center.x - width / 2, y: baseline + font.descender))
            return
        }
        ink.setFill()
        if battery.isCharging {
            let bolt = NSBezierPath()
            let points: [(CGFloat, CGFloat)] = [(10.9, 20), (7.6, 16.3), (9.6, 16.3), (9.1, 13.6), (12.4, 17.3), (10.4, 17.3)]
            bolt.move(to: NSPoint(x: points[0].0, y: points[0].1))
            for p in points.dropFirst() { bolt.line(to: NSPoint(x: p.0, y: p.1)) }
            bolt.close()
            bolt.fill()
        } else {
            // Upright plug: two prongs, a body and a short cord.
            NSBezierPath(rect: NSRect(x: 8.5, y: 18, width: 0.9, height: 2)).fill()
            NSBezierPath(rect: NSRect(x: 10.6, y: 18, width: 0.9, height: 2)).fill()
            NSBezierPath(roundedRect: NSRect(x: 7.7, y: 15.4, width: 4.6, height: 2.9), xRadius: 1.1, yRadius: 1.1).fill()
            NSBezierPath(rect: NSRect(x: 9.5, y: 14.2, width: 1, height: 1.5)).fill()
        }
    }

    private static func drawNetwork(_ network: NetworkDisplay, ink: NSColor, launch: LaunchAnimation?) {
        switch network {
        case .ethernet:
            drawEthernet(ink: ink)
        case .hotspot:
            drawHotspot(ink: ink, launch: launch)
        case .off, .disconnected, .connected:
            drawWiFi(network, ink: ink, launch: launch)
        }
    }

    private static func drawWiFi(_ network: NetworkDisplay, ink: NSColor, launch: LaunchAnimation?) {
        let bars: Int?
        switch network {
        case .connected(let count):
            bars = count
        case .off, .disconnected:
            bars = 0
        case .hotspot, .ethernet:
            return
        }
        let apex = NSPoint(x: 10, y: 6.7)
        func color(_ bar: Int) -> NSColor {
            guard let bars else { return ink } // associated, RSSI temporarily unavailable
            return bars >= bar ? ink : ink.withAlphaComponent(dim)
        }

        let dot = 1.15 * (launch?.wifi(1) ?? 1)
        color(1).setFill()
        NSBezierPath(ovalIn: NSRect(x: apex.x - dot, y: apex.y - dot, width: 2 * dot, height: 2 * dot)).fill()
        for (bar, r) in [(2, CGFloat(3.3)), (3, CGFloat(6.0))] {
            let amount = launch?.wifi(bar) ?? 1
            guard amount > 0 else { continue }
            // Each arc pushes outward from the dot.
            let arc = NSBezierPath()
            arc.appendArc(withCenter: apex, radius: r * (0.5 + 0.5 * amount),
                          startAngle: 90 - 45 * min(amount, 1), endAngle: 90 + 45 * min(amount, 1))
            arc.lineWidth = 1.6 * min(amount, 1)
            arc.lineCapStyle = .round
            color(bar).setStroke()
            arc.stroke()
        }
        if network == .off, launch.map({ $0.wifi(3) > 0.5 }) ?? true {
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: 6.6, y: 12.6))
            slash.line(to: NSPoint(x: 13.8, y: 5.8))
            slash.lineWidth = 1.5
            slash.lineCapStyle = .round
            ink.setStroke()
            slash.stroke()
        }
    }

    private static func drawHotspot(ink: NSColor, launch: LaunchAnimation?) {
        let config = NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            .applying(.init(hierarchicalColor: ink))
        guard let symbol = NSImage(systemSymbolName: "personalhotspot", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else {
            drawWiFi(.connected(bars: nil), ink: ink, launch: launch)
            return
        }
        let scale = min(10.5 / symbol.size.width, 9.2 / symbol.size.height)
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        symbol.draw(in: NSRect(x: center.x - size.width / 2,
                               y: center.y - size.height / 2,
                               width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: 1)
    }

    /// The original project's wired-port primitive: two chevrons around three dots.
    private static func drawEthernet(ink: NSColor) {
        let chevrons: [[NSPoint]] = [
            [NSPoint(x: 7.8001, y: 11.0595), NSPoint(x: 5.7406, y: 9.0), NSPoint(x: 7.8001, y: 6.9405)],
            [NSPoint(x: 12.1999, y: 11.0595), NSPoint(x: 14.2594, y: 9.0), NSPoint(x: 12.1999, y: 6.9405)]
        ]
        ink.setStroke()
        for points in chevrons {
            let path = NSBezierPath()
            path.move(to: points[0])
            path.line(to: points[1])
            path.line(to: points[2])
            path.lineWidth = 0.8144
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        }
        let dotRadius: CGFloat = 0.4072
        let dotY: CGFloat = 9.0
        let dotXs: [CGFloat] = [8.3711, 10.0, 11.6289]
        ink.setFill()
        for x in dotXs {
            NSBezierPath(ovalIn: NSRect(x: x - dotRadius, y: dotY - dotRadius,
                                        width: dotRadius * 2, height: dotRadius * 2)).fill()
        }
    }

    private static func drawDevice(_ flash: DeviceFlash) {
        let config = NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            .applying(.init(hierarchicalColor: .systemBlue))
        guard let symbol = NSImage(systemSymbolName: flash.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let scale = min(11.5 / symbol.size.width, 9.5 / symbol.size.height) * flash.scale
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        symbol.draw(in: NSRect(x: center.x - size.width / 2, y: 8.9 - size.height / 2,
                               width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: flash.amount)
    }

    private static func volumeSteps(level: Double, isMuted: Bool) -> Int {
        if isMuted { return 0 }
        let clamped = level.isFinite ? min(max(level, 0), 1) : 0
        if clamped == 0 { return 0 }
        if clamped <= 0.25 { return 1 }
        if clamped <= 0.50 { return 2 }
        if clamped <= 0.75 { return 3 }
        return 4
    }

    private static func drawVolume(_ level: Double, isMuted: Bool, ink: NSColor,
                                   launch: LaunchAnimation?, fillOnly: Bool) {
        switch AppSettings.shared.volumeDisplayStyle {
        case .dots:
            drawVolumeDots(level: level, isMuted: isMuted, ink: ink, launch: launch, fillOnly: fillOnly)
        case .arc:
            drawVolumeArc(level: level, isMuted: isMuted, ink: ink, launch: launch, fillOnly: fillOnly)
        }
    }

    private static func drawVolumeDots(level: Double, isMuted: Bool, ink: NSColor,
                                       launch: LaunchAnimation?, fillOnly: Bool) {
        let activeCount = volumeSteps(level: level, isMuted: isMuted)
        for i in 0..<4 {
            let isActive = i < activeCount
            if fillOnly && !isActive { continue }
            let angle = (237 + CGFloat(i) * 22) * .pi / 180
            let p = NSPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            let paint = isActive ? ink : ink.withAlphaComponent(dim)
            paint.setFill()
            let r = 1.1 * (launch?.volume(i) ?? 1)
            NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).fill()
        }
    }

    private static func drawVolumeArc(level: Double, isMuted: Bool, ink: NSColor,
                                      launch: LaunchAnimation?, fillOnly: Bool) {
        let launchAmount = min(max(launch?.volume(0) ?? 1, 0), 1)
        if !fillOnly {
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius,
                            startAngle: volumeArcStartAngle, endAngle: volumeArcEndAngle,
                            clockwise: false)
            track.lineWidth = volumeArcLineWidth
            track.lineCapStyle = .round
            ink.withAlphaComponent(dim * launchAmount).setStroke()
            track.stroke()
        }

        let clamped = level.isFinite ? min(max(level, 0), 1) : 0
        let progress = isMuted ? 0 : clamped
        guard progress > 0, launchAmount > 0 else { return }
        let sweep = volumeArcEndAngle - volumeArcStartAngle
        let fill = NSBezierPath()
        fill.appendArc(withCenter: center, radius: radius,
                       startAngle: volumeArcStartAngle,
                       endAngle: volumeArcStartAngle + sweep * CGFloat(progress) * launchAmount,
                       clockwise: false)
        fill.lineWidth = volumeArcLineWidth
        fill.lineCapStyle = .round
        ink.setStroke()
        fill.stroke()
    }

    private static func grow(around point: NSPoint, by scale: CGFloat) {
        guard scale != 1, let context = NSGraphicsContext.current?.cgContext else { return }
        context.translateBy(x: point.x * (1 - scale), y: point.y * (1 - scale))
        context.scaleBy(x: scale, y: scale)
    }

    /// The colored layer: drawn by `IconColorOverlayView` on top of the template image, in the
    /// same 20 x 20 grid so it lines up exactly.
    static func drawColorOverlay(snapshot: Snapshot, tint: NSColor?, volumeTint: NSColor?,
                                 flash: DeviceFlash?, launch: LaunchAnimation?,
                                 cpu: Double = 0, memory: Double = 0,
                                 cpuColor: NSColor? = nil, memoryColor: NSColor? = nil,
                                 in view: NSView) {
        guard tint != nil || volumeTint != nil || flash != nil || cpuColor != nil || memoryColor != nil else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // The menu bar's appearance follows the actual background, so achromatic user colors
        // are recolored against it (white on dark, black on light), like the template layer.
        let appearance = view.effectiveAppearance
        func background(_ color: NSColor) -> NSColor { colorForBackground(color, effectiveAppearance: appearance) }
        let reservedWidth = ActivityMeter.width()
        ctx.saveGState()
        ctx.translateBy(x: (view.bounds.width - (displaySize + reservedWidth)) / 2,
                        y: (view.bounds.height - displaySize) / 2)
        ctx.scaleBy(x: displaySize / side, y: displaySize / side)
        defer { ctx.restoreGState() }
        if let tint {
            ring(CGFloat(snapshot.battery?.level ?? 1) * (launch?.level ?? 1), background(tint))
            if let battery = snapshot.battery {
                // Keep the top gap so the template's bolt/plug/percentage shows through.
                cutTopGap(halfGap(powerGapWidth(battery), amount: launch?.power ?? 1))
            }
        }
        if let volumeTint {
            drawVolume(snapshot.isMuted ? 0 : snapshot.volume ?? 0, isMuted: snapshot.isMuted,
                       ink: background(volumeTint), launch: launch, fillOnly: true)
        }
        drawBarColors(cpu: cpu, memory: memory,
                      cpuColor: cpuColor.map(background), memoryColor: memoryColor.map(background))
        if let flash {
            drawDevice(flash)
        }
    }
}

/// Sits over the status button and draws the colored icon parts; clicks pass through to the button.
final class IconColorOverlayView: NSView {
    private var snapshot = Snapshot()
    private var tint: NSColor?
    private var volumeTint: NSColor?
    private var flash: DeviceFlash?
    private var launch: LaunchAnimation?
    private var cpu = 0.0
    private var memory = 0.0
    private var cpuColor: NSColor?
    private var memoryColor: NSColor?

    func update(snapshot: Snapshot, tint: NSColor?, volumeTint: NSColor?,
                flash: DeviceFlash?, launch: LaunchAnimation?,
                cpu: Double = 0, memory: Double = 0,
                cpuColor: NSColor? = nil, memoryColor: NSColor? = nil) {
        self.snapshot = snapshot
        self.tint = tint
        self.volumeTint = volumeTint
        self.flash = flash
        self.launch = launch
        self.cpu = cpu
        self.memory = memory
        self.cpuColor = cpuColor
        self.memoryColor = memoryColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        StatusIcon.drawColorOverlay(snapshot: snapshot, tint: tint, volumeTint: volumeTint,
                                    flash: flash, launch: launch,
                                    cpu: cpu, memory: memory, cpuColor: cpuColor, memoryColor: memoryColor,
                                    in: self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
