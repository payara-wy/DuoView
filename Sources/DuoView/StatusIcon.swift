// SPDX-License-Identifier: Apache-2.0
// Portions adapted from Status Trio (https://github.com/lingyired/status-trio),
// Copyright 2026 lingyired, licensed under the Apache License, Version 2.0.
// Modifications Copyright 2026 payara.
//
// Changes: adapted and simplified for DuoView.

import AppKit

/// A Bluetooth device shown in place of Wi-Fi; `amount` fades it in and out (0...1).
struct DeviceFlash: Equatable {
    var symbol: String
    var amount: CGFloat
    var scale: CGFloat = 1
}

/// Ring = battery, center = network, bottom = volume (dots or arc), right = CPU/memory bars.
///
/// Rendered in a single crisp pass inside `StatusIconView` with a 20x20 grid scaled to a fixed
/// 22pt circular icon and 1:1 pixel-aligned activity bars.
enum StatusIcon {
    /// Fixed size in the menu bar, in points.
    static let displaySize: CGFloat = 22
    private static let horizontalPadding: CGFloat = 8
    /// Logical coordinate grid for the circular icon.
    private static let side: CGFloat = 20
    private static let center = NSPoint(x: 10, y: 10)
    private static let radius: CGFloat = 8.7
    static let defaultDim: CGFloat = 0.28
    private static let volumeArcStartAngle: CGFloat = 238.18
    private static let volumeArcEndAngle: CGFloat = 300.88
    private static let volumeArcLineWidth: CGFloat = 1.65

    static func statusItemLength(reservedWidth: CGFloat = ActivityMeter.width()) -> CGFloat {
        displaySize + reservedWidth + horizontalPadding
    }

    private static let numberFont62: NSFont = makeNumberFont(size: 6.2)
    private static let numberFont72: NSFont = makeNumberFont(size: 7.2)
    private static var gapWidthCache: [Int: CGFloat] = [:]
    private static var powerNumberCache: [String: (number: NSAttributedString, width: CGFloat)] = [:]
    private static var symbolCache: [String: NSImage] = [:]

    private static func makeNumberFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .bold)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    private static func numberFont(forPercent percent: Int) -> NSFont {
        percent >= 100 ? numberFont62 : numberFont72
    }

    /// Default menu bar ink follows the effective appearance: white on dark, black on light.
    private static func defaultInk(for appearance: NSAppearance) -> NSColor {
        let darkNames: [NSAppearance.Name] = [
            .darkAqua, .vibrantDark,
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark
        ]
        let lightNames: [NSAppearance.Name] = [
            .aqua, .vibrantLight,
            .accessibilityHighContrastAqua, .accessibilityHighContrastVibrantLight
        ]
        let match = appearance.bestMatch(from: darkNames + lightNames)
        return (match.map { darkNames.contains($0) } ?? false) ? .white : .black
    }

    /// Custom colors are drawn strictly as chosen; only normalize the color space.
    static func colorForBackground(_ color: NSColor, effectiveAppearance: NSAppearance) -> NSColor {
        if color.type == .componentBased, color.colorSpace == .sRGB { return color }
        var converted: NSColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            converted = color.usingColorSpace(.sRGB)
        }
        return converted ?? defaultInk(for: effectiveAppearance)
    }

    private static func cachedSymbol(named name: String,
                                     config: @autoclosure () -> NSImage.SymbolConfiguration,
                                     cacheKey: String) -> NSImage? {
        if let cached = symbolCache[cacheKey] { return cached }
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config()),
            symbol.size.width > 0, symbol.size.height > 0 else { return nil }
        if symbolCache.count > 32 { symbolCache.removeAll(keepingCapacity: true) }
        symbolCache[cacheKey] = symbol
        return symbol
    }

    static func snapToPixel(_ value: CGFloat, in view: NSView) -> CGFloat {
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        return (value * scale).rounded() / scale
    }

    enum BarKind {
        case cpu
        case memory
    }

    struct BarGeometry {
        let kind: BarKind
        let rect: NSRect
    }

    /// Single-layer renderer: draws the entire icon + bars once in crisp vector coordinates.
    static func draw(snapshot: Snapshot, tint: NSColor?, volumeTint: NSColor?,
                     flash: DeviceFlash?, launch: LaunchAnimation?,
                     cpu: Double = 0, memory: Double = 0,
                     cpuVisible: Bool = true, memoryVisible: Bool = true,
                     showCPU: Bool = true, showMemory: Bool = true,
                     cpuColor: NSColor? = nil, memoryColor: NSColor? = nil,
                     dimOpacity: CGFloat = defaultDim,
                     volumeDisplayStyle: VolumeDisplayStyle = .dots,
                     dirtyRect: NSRect? = nil,
                     in view: NSView) {
        guard !view.bounds.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let appearance = view.effectiveAppearance
        let baseInk = defaultInk(for: appearance)
        let dim = dimOpacity.isFinite ? min(max(dimOpacity, 0), 1) : Self.defaultDim
        func resolve(_ color: NSColor?) -> NSColor? {
            color.map { colorForBackground($0, effectiveAppearance: appearance) }
        }

        let reservedWidth = ActivityMeter.width(showCPU: showCPU, showMemory: showMemory)
        let totalWidth = displaySize + reservedWidth
        let originX = snapToPixel((view.bounds.width - totalWidth) / 2, in: view)
        let originY = snapToPixel((view.bounds.height - displaySize) / 2, in: view)
        let circleRect = NSRect(x: originX, y: originY, width: displaySize, height: displaySize)
        let bars = barGeometries(originX: originX, showCPU: showCPU, showMemory: showMemory, in: view)
        let barsRect = bars.reduce(NSRect.null) { partial, g in
            partial.union(g.rect)
        }
        let drawCircle = dirtyRect == nil || dirtyRect!.intersects(circleRect)
        let drawBarArea = !bars.isEmpty && (dirtyRect == nil || dirtyRect!.intersects(barsRect))

        // 1. Circular icon (battery ring, power badge, network/flash, volume) in 20 x 20 grid.
        if drawCircle {
            ctx.saveGState()
            ctx.translateBy(x: originX, y: originY)
            ctx.scaleBy(x: displaySize / side, y: displaySize / side)

            let needsTopCut = snapshot.battery != nil && (launch?.power ?? 1) > 0
            ctx.beginTransparencyLayer(in: CGRect(x: 0, y: 0, width: side, height: side), auxiliaryInfo: nil)
            drawBattery(snapshot.battery, trackInk: baseInk, fillInk: resolve(tint) ?? baseInk,
                        dim: dim, launch: launch)
            if needsTopCut, let battery = snapshot.battery {
                cutTopGap(halfGap(powerGapWidth(battery), amount: launch?.power ?? 1))
            }
            ctx.endTransparencyLayer()

            drawPower(snapshot.battery, ink: baseInk, amount: launch?.power ?? 1)

            if let flash {
                if flash.amount < 1 {
                    ctx.saveGState()
                    ctx.setAlpha(1 - flash.amount)
                    ctx.beginTransparencyLayer(in: CGRect(x: 0, y: 0, width: side, height: side), auxiliaryInfo: nil)
                    drawNetwork(snapshot.network, ink: baseInk, dim: dim, launch: launch)
                    ctx.endTransparencyLayer()
                    ctx.restoreGState()
                }
            } else {
                drawNetwork(snapshot.network, ink: baseInk, dim: dim, launch: launch)
            }

            ctx.beginTransparencyLayer(in: CGRect(x: 0, y: 0, width: side, height: side), auxiliaryInfo: nil)
            drawVolume(snapshot.isMuted ? 0 : snapshot.volume, isMuted: snapshot.isMuted,
                       trackInk: baseInk, activeInk: resolve(volumeTint) ?? baseInk,
                       dim: dim, launch: launch, style: volumeDisplayStyle)
            ctx.endTransparencyLayer()

            if let flash {
                drawDevice(flash)
            }
            ctx.restoreGState()
        }

        // 2. CPU / memory bars drawn in 1:1 pixel-aligned point space.
        if drawBarArea {
            drawBars(cpu: cpu, memory: memory,
                     cpuVisible: cpuVisible, memoryVisible: memoryVisible,
                     showCPU: showCPU, showMemory: showMemory,
                     defaultInk: baseInk,
                     cpuColor: resolve(cpuColor),
                     memoryColor: resolve(memoryColor),
                     dim: dim,
                     originX: originX,
                     in: view)
        }
    }

    static func barGeometries(originX: CGFloat, showCPU: Bool, showMemory: Bool,
                              in view: NSView) -> [BarGeometry] {
        let barWidth = ActivityMeter.barSize.width
        let barHeight = min(ActivityMeter.barSize.height, max(8, floor(view.bounds.height - 2)))
        let bottom = snapToPixel((view.bounds.height - barHeight) / 2, in: view)
        var x = originX + displaySize + ActivityMeter.leading
        var result: [BarGeometry] = []
        if showCPU {
            let rect = view.backingAlignedRect(
                NSRect(x: x, y: bottom, width: barWidth, height: barHeight),
                options: .alignAllEdgesNearest
            )
            result.append(BarGeometry(kind: .cpu, rect: rect))
            x += barWidth + ActivityMeter.gap
        }
        if showMemory {
            let rect = view.backingAlignedRect(
                NSRect(x: x, y: bottom, width: barWidth, height: barHeight),
                options: .alignAllEdgesNearest
            )
            result.append(BarGeometry(kind: .memory, rect: rect))
        }
        return result
    }

    private static func drawBars(cpu: Double, memory: Double,
                                 cpuVisible: Bool, memoryVisible: Bool,
                                 showCPU: Bool, showMemory: Bool,
                                 defaultInk: NSColor,
                                 cpuColor: NSColor?, memoryColor: NSColor?,
                                 dim: CGFloat, originX: CGFloat, in view: NSView) {
        for g in barGeometries(originX: originX, showCPU: showCPU, showMemory: showMemory, in: view) {
            let visible: Bool
            let level: Double
            let fillInk: NSColor
            switch g.kind {
            case .cpu:
                visible = cpuVisible
                level = cpu
                fillInk = cpuColor ?? defaultInk
            case .memory:
                visible = memoryVisible
                level = memory
                fillInk = memoryColor ?? defaultInk
            }
            guard visible else { continue }
            let clamped: CGFloat
            if level.isFinite {
                clamped = CGFloat(min(max(level, 0), 1))
            } else {
                clamped = 0
            }
            let trackRect = g.rect
            let radius = trackRect.width / 2
            let capsule = NSBezierPath(roundedRect: trackRect, xRadius: radius, yRadius: radius)

            if dim > 0, clamped < 1 {
                NSGraphicsContext.current?.saveGraphicsState()
                capsule.addClip()
                defaultInk.withAlphaComponent(dim).setFill()
                NSBezierPath(rect: NSRect(x: trackRect.minX,
                                          y: trackRect.minY + trackRect.height * clamped,
                                          width: trackRect.width,
                                          height: trackRect.height * (1 - clamped))).fill()
                NSGraphicsContext.current?.restoreGraphicsState()
            }
            guard clamped > 0 else { continue }

            if clamped == 1 {
                fillInk.setFill()
                capsule.fill()
            } else {
                NSGraphicsContext.current?.saveGraphicsState()
                capsule.addClip()
                fillInk.setFill()
                NSBezierPath(rect: NSRect(x: trackRect.minX, y: trackRect.minY,
                                          width: trackRect.width,
                                          height: trackRect.height * clamped)).fill()
                NSGraphicsContext.current?.restoreGraphicsState()
            }
        }
    }

    private static func ring(from startFraction: CGFloat, to endFraction: CGFloat,
                             _ color: NSColor) {
        let clampedStart = min(max(startFraction, 0), 1)
        let clampedEnd = min(max(endFraction, 0), 1)
        guard clampedEnd > clampedStart else { return }
        let start: CGFloat = 212, sweep: CGFloat = 244 // clockwise, open at the bottom
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: radius,
                       startAngle: start - sweep * clampedStart,
                       endAngle: start - sweep * clampedEnd,
                       clockwise: true)
        path.lineWidth = 1.9
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    private static func drawBattery(_ battery: Battery?, trackInk: NSColor, fillInk: NSColor,
                                    dim: CGFloat, launch: LaunchAnimation?) {
        let trackFraction = min(max(launch?.track ?? 1, 0), 1)
        let levelFraction = min(max(CGFloat(battery?.level ?? 1) * (launch?.level ?? 1), 0),
                                trackFraction)
        if dim > 0, trackFraction > levelFraction {
            ring(from: levelFraction, to: trackFraction, trackInk.withAlphaComponent(dim))
        }
        if levelFraction > 0 {
            ring(from: 0, to: levelFraction, fillInk)
        }
    }

    /// The bolt/plug (on power) or the percentage number (on battery) that opens the top gap.
    private static func powerNumber(for percent: Int, ink: NSColor) -> (number: NSAttributedString, width: CGFloat) {
        let inkKey = ink == .white ? "white" : "black"
        let key = "\(percent)-\(inkKey)"
        if let cached = powerNumberCache[key] { return cached }
        let font = numberFont(forPercent: percent)
        let number = NSAttributedString(string: "\(percent)", attributes: [
            .font: font, .foregroundColor: ink, .kern: -0.2
        ])
        let result = (number, number.size().width)
        if powerNumberCache.count > 64 { powerNumberCache.removeAll(keepingCapacity: true) }
        powerNumberCache[key] = result
        return result
    }

    private static func powerGapWidth(_ battery: Battery) -> CGFloat {
        if battery.isCharging || battery.isPluggedIn { return 5.3 }
        let percent = Int((battery.level * 100).rounded())
        if let cached = gapWidthCache[percent] { return cached }
        let width = powerNumber(for: percent, ink: .black).width
        gapWidthCache[percent] = width
        return width
    }

    private static func halfGap(_ width: CGFloat, amount: CGFloat) -> CGFloat {
        min(amount, 1) * asin(min((width / 2 + 1) / radius, 1)) * 180 / .pi
    }

    /// Clears the top of the ring inside the battery transparency layer.
    private static func cutTopGap(_ halfGap: CGFloat) {
        NSGraphicsContext.current?.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .clear
        let gap = NSBezierPath()
        gap.appendArc(withCenter: center, radius: radius, startAngle: 90 - halfGap, endAngle: 90 + halfGap)
        gap.lineWidth = 3
        NSColor.black.setStroke()
        gap.stroke()
        NSGraphicsContext.current?.restoreGraphicsState()
    }

    /// Draws the bolt (charging), plug (plugged in), or percentage (on battery) inside the top gap.
    private static func drawPower(_ battery: Battery?, ink: NSColor, amount: CGFloat) {
        guard let battery, amount > 0 else { return }
        let onPower = battery.isCharging || battery.isPluggedIn
        let width = powerGapWidth(battery)

        NSGraphicsContext.current?.saveGraphicsState()
        defer { NSGraphicsContext.current?.restoreGraphicsState() }
        grow(around: NSPoint(x: center.x, y: 17), by: amount)
        guard onPower else {
            let percent = Int((battery.level * 100).rounded())
            let cached = powerNumber(for: percent, ink: ink)
            let font = numberFont(forPercent: percent)
            let baseline = side - font.capHeight - 0.7
            cached.number.draw(at: NSPoint(x: center.x - width / 2, y: baseline + font.descender))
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
            NSBezierPath(rect: NSRect(x: 8.5, y: 18, width: 0.9, height: 2)).fill()
            NSBezierPath(rect: NSRect(x: 10.6, y: 18, width: 0.9, height: 2)).fill()
            NSBezierPath(roundedRect: NSRect(x: 7.7, y: 15.4, width: 4.6, height: 2.9), xRadius: 1.1, yRadius: 1.1).fill()
            NSBezierPath(rect: NSRect(x: 9.5, y: 14.2, width: 1, height: 1.5)).fill()
        }
    }

    private static func drawNetwork(_ network: NetworkDisplay, ink: NSColor, dim: CGFloat, launch: LaunchAnimation?) {
        switch network {
        case .ethernet:
            drawEthernet(ink: ink, launch: launch)
        case .hotspot:
            drawHotspot(ink: ink, dim: dim, launch: launch)
        case .off, .disconnected, .connected:
            drawWiFi(network, ink: ink, dim: dim, launch: launch)
        }
    }

    private static func drawWiFi(_ network: NetworkDisplay, ink: NSColor, dim: CGFloat, launch: LaunchAnimation?) {
        let trackDim = (network == .off || network == .disconnected) ? max(dim, 0.22) : dim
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
            guard let bars else { return ink }
            return bars >= bar ? ink : ink.withAlphaComponent(trackDim)
        }
        func isVisible(_ bar: Int) -> Bool {
            guard let bars else { return true }
            return bars >= bar || trackDim > 0
        }

        if isVisible(1) {
            let dot = 1.15 * (launch?.wifi(1) ?? 1)
            color(1).setFill()
            NSBezierPath(ovalIn: NSRect(x: apex.x - dot, y: apex.y - dot, width: 2 * dot, height: 2 * dot)).fill()
        }
        for (bar, r) in [(2, CGFloat(3.3)), (3, CGFloat(6.0))] {
            let amount = launch?.wifi(bar) ?? 1
            guard amount > 0, isVisible(bar) else { continue }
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

    private static func drawHotspot(ink: NSColor, dim: CGFloat, launch: LaunchAnimation?) {
        let key = ink == .white ? "personalhotspot-dark" : "personalhotspot-light"
        guard let symbol = cachedSymbol(named: "personalhotspot", config: NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            .applying(.init(hierarchicalColor: ink)), cacheKey: key) else {
            drawWiFi(.connected(bars: nil), ink: ink, dim: dim, launch: launch)
            return
        }
        let amount = min(max(launch?.wifi(1) ?? 1, 0), 1)
        guard amount > 0 else { return }
        let scale = min(10.5 / symbol.size.width, 9.2 / symbol.size.height) * (0.3 + 0.7 * amount)
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        symbol.draw(in: NSRect(x: center.x - size.width / 2,
                               y: center.y - size.height / 2,
                               width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: amount)
    }

    private static func drawEthernet(ink: NSColor, launch: LaunchAnimation?) {
        let amount = min(max(launch?.wifi(1) ?? 1, 0), 1)
        guard amount > 0 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let scale = 0.3 + 0.7 * amount
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -center.x, y: -center.y)
        ctx.setAlpha(amount)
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
        guard let symbol = cachedSymbol(named: flash.symbol,
                                        config: NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
                                            .applying(.init(hierarchicalColor: .systemBlue)),
                                        cacheKey: "\(flash.symbol)-blue") else { return }
        let scale = min(11.5 / symbol.size.width, 9.5 / symbol.size.height) * flash.scale
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        symbol.draw(in: NSRect(x: center.x - size.width / 2, y: 8.9 - size.height / 2,
                               width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: flash.amount)
    }

    private static func volumeSteps(level: Double?, isMuted: Bool) -> Int {
        if isMuted { return 0 }
        guard let level, level.isFinite else { return 0 }
        let clamped = min(max(level, 0), 1)
        if clamped == 0 { return 0 }
        if clamped <= 0.25 { return 1 }
        if clamped <= 0.50 { return 2 }
        if clamped <= 0.75 { return 3 }
        return 4
    }

    private static func drawVolume(_ level: Double?, isMuted: Bool,
                                   trackInk: NSColor, activeInk: NSColor,
                                   dim: CGFloat, launch: LaunchAnimation?,
                                   style: VolumeDisplayStyle) {
        switch style {
        case .dots:
            drawVolumeDots(level: level, isMuted: isMuted, trackInk: trackInk, activeInk: activeInk, dim: dim, launch: launch)
        case .arc:
            drawVolumeArc(level: level, isMuted: isMuted, trackInk: trackInk, activeInk: activeInk, dim: dim, launch: launch)
        }
    }

    private static func drawVolumeDots(level: Double?, isMuted: Bool,
                                       trackInk: NSColor, activeInk: NSColor,
                                       dim: CGFloat, launch: LaunchAnimation?) {
        if !isMuted, level == nil {
            // Fixed-level output: show four half-lit dots rather than the muted/zero state.
            for i in 0..<4 {
                let angle = (237 + CGFloat(i) * 22) * .pi / 180
                let p = NSPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
                trackInk.withAlphaComponent(0.5 * (launch?.volume(i) ?? 1)).setFill()
                let r = 1.1 * (launch?.volume(i) ?? 1)
                NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).fill()
            }
            return
        }
        let activeCount = volumeSteps(level: level, isMuted: isMuted)
        for i in 0..<4 {
            let isActive = i < activeCount
            if !isActive && dim <= 0 { continue }
            let angle = (237 + CGFloat(i) * 22) * .pi / 180
            let p = NSPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            let paint = isActive ? activeInk : trackInk.withAlphaComponent(dim)
            paint.setFill()
            let r = 1.1 * (launch?.volume(i) ?? 1)
            NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).fill()
        }
    }

    private static func drawVolumeArc(level: Double?, isMuted: Bool,
                                      trackInk: NSColor, activeInk: NSColor,
                                      dim: CGFloat, launch: LaunchAnimation?) {
        let launchAmount = min(max(launch?.volume(0) ?? 1, 0), 1)
        if !isMuted, level == nil {
            let fixed = NSBezierPath()
            fixed.appendArc(withCenter: center, radius: radius,
                            startAngle: volumeArcStartAngle, endAngle: volumeArcEndAngle,
                            clockwise: false)
            fixed.lineWidth = volumeArcLineWidth
            fixed.lineCapStyle = .round
            trackInk.withAlphaComponent(0.5 * launchAmount).setStroke()
            fixed.stroke()
            return
        }
        let clamped = level?.isFinite == true ? min(max(level!, 0), 1) : 0
        let progress = isMuted ? 0 : clamped

        let sweep = volumeArcEndAngle - volumeArcStartAngle
        let fillAmount = CGFloat(progress) * launchAmount
        let fillEnd = volumeArcStartAngle + sweep * fillAmount
        if dim > 0, launchAmount > 0, fillEnd < volumeArcEndAngle {
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius,
                            startAngle: fillEnd, endAngle: volumeArcEndAngle,
                            clockwise: false)
            track.lineWidth = volumeArcLineWidth
            track.lineCapStyle = .round
            trackInk.withAlphaComponent(dim * launchAmount).setStroke()
            track.stroke()
        }

        guard fillAmount > 0 else { return }
        let fill = NSBezierPath()
        fill.appendArc(withCenter: center, radius: radius,
                       startAngle: volumeArcStartAngle,
                       endAngle: fillEnd,
                       clockwise: false)
        fill.lineWidth = volumeArcLineWidth
        fill.lineCapStyle = .round
        activeInk.setStroke()
        fill.stroke()
    }

    private static func grow(around point: NSPoint, by scale: CGFloat) {
        guard scale != 1, let context = NSGraphicsContext.current?.cgContext else { return }
        context.translateBy(x: point.x * (1 - scale), y: point.y * (1 - scale))
        context.scaleBy(x: scale, y: scale)
    }


    static func accessibilitySummary(snapshot: Snapshot, cpu: Double, memory: Double,
                                     settings: AppSettings) -> String {
        var parts: [String] = []
        if let battery = snapshot.battery {
            let percent = Int((min(max(battery.level, 0), 1) * 100).rounded())
            if battery.isCharging {
                parts.append("正在充电，电量 \(percent)%")
            } else if battery.isPluggedIn {
                parts.append("已接通电源，未充电，电量 \(percent)%")
            } else {
                parts.append("使用电池，电量 \(percent)%")
            }
        } else {
            parts.append("未检测到电池")
        }
        switch snapshot.network {
        case .ethernet: parts.append("以太网已连接")
        case .hotspot: parts.append("个人热点已连接")
        case .off: parts.append("Wi-Fi 已关闭")
        case .disconnected: parts.append("Wi-Fi 未连接")
        case .connected(let bars):
            switch bars {
            case 3: parts.append("Wi-Fi 已连接，信号强")
            case 2: parts.append("Wi-Fi 已连接，信号中等")
            case 1: parts.append("Wi-Fi 已连接，信号弱")
            case 0: parts.append("Wi-Fi 已连接，信号很弱")
            default: parts.append("Wi-Fi 已连接")
            }
        }
        if snapshot.isMuted {
            parts.append("已静音")
        } else if let volume = snapshot.volume, volume.isFinite {
            let percent = Int((min(max(volume, 0), 1) * 100).rounded())
            if snapshot.isBluetoothOutput {
                parts.append("蓝牙输出，音量 \(percent)%")
            } else {
                parts.append("音量 \(percent)%")
            }
        } else if !snapshot.isMuted {
            parts.append("音量不可调")
        }
        if settings.showCPU {
            let percent = Int((min(max(cpu.isFinite ? cpu : 0, 0), 1) * 100).rounded())
            parts.append("CPU 使用率 \(percent)%")
        }
        if settings.showMemory {
            let percent = Int((min(max(memory.isFinite ? memory : 0, 0), 1) * 100).rounded())
            parts.append("内存使用率 \(percent)%")
        }
        return parts.joined(separator: "；")
    }
}

/// Draws the entire menu bar icon in a single pixel-aligned pass; clicks pass through to the button.
final class StatusIconView: NSView {
    private var snapshot = Snapshot()
    private var tint: NSColor?
    private var volumeTint: NSColor?
    private var flash: DeviceFlash?
    private var launch: LaunchAnimation?
    private var cpu = 0.0
    private var memory = 0.0
    private var cpuVisible = false
    private var memoryVisible = false
    private var showCPU = true
    private var showMemory = true
    private var cpuColor: NSColor?
    private var memoryColor: NSColor?
    private var dimOpacity: CGFloat = StatusIcon.defaultDim
    private var volumeDisplayStyle: VolumeDisplayStyle = .dots
    private var hasDrawn = false

    override var isOpaque: Bool { false }

    func update(snapshot: Snapshot, tint: NSColor?, volumeTint: NSColor?,
                flash: DeviceFlash?, launch: LaunchAnimation?,
                cpu: Double = 0, memory: Double = 0,
                cpuVisible: Bool = true, memoryVisible: Bool = true,
                showCPU: Bool = true, showMemory: Bool = true,
                cpuColor: NSColor? = nil, memoryColor: NSColor? = nil,
                dimOpacity: CGFloat = StatusIcon.defaultDim,
                volumeDisplayStyle: VolumeDisplayStyle = .dots) {
        let circleChanged = !hasDrawn || self.snapshot != snapshot || self.tint != tint ||
            self.volumeTint != volumeTint || self.flash != flash || self.launch != launch ||
            self.showCPU != showCPU || self.showMemory != showMemory ||
            self.dimOpacity != dimOpacity || self.volumeDisplayStyle != volumeDisplayStyle
        let barsChanged = self.cpu != cpu || self.memory != memory ||
            self.cpuVisible != cpuVisible || self.memoryVisible != memoryVisible ||
            self.cpuColor != cpuColor || self.memoryColor != memoryColor
        self.snapshot = snapshot
        self.tint = tint
        self.volumeTint = volumeTint
        self.flash = flash
        self.launch = launch
        self.cpu = cpu
        self.memory = memory
        self.cpuVisible = cpuVisible
        self.memoryVisible = memoryVisible
        self.showCPU = showCPU
        self.showMemory = showMemory
        self.cpuColor = cpuColor
        self.memoryColor = memoryColor
        self.dimOpacity = dimOpacity
        self.volumeDisplayStyle = volumeDisplayStyle
        hasDrawn = true
        if bounds.isEmpty || circleChanged {
            needsDisplay = true
        } else if barsChanged {
            let reservedWidth = ActivityMeter.width(showCPU: showCPU, showMemory: showMemory)
            let totalWidth = StatusIcon.displaySize + reservedWidth
            let originX = StatusIcon.snapToPixel((bounds.width - totalWidth) / 2, in: self)
            let barsRect = StatusIcon.barGeometries(originX: originX, showCPU: showCPU,
                                                    showMemory: showMemory, in: self)
                .reduce(NSRect.null) { partial, g in
                    partial.union(g.rect)
                }
            if !barsRect.isNull { setNeedsDisplay(barsRect) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        StatusIcon.draw(snapshot: snapshot, tint: tint, volumeTint: volumeTint,
                        flash: flash, launch: launch,
                        cpu: cpu, memory: memory,
                        cpuVisible: cpuVisible, memoryVisible: memoryVisible,
                        showCPU: showCPU, showMemory: showMemory,
                        cpuColor: cpuColor, memoryColor: memoryColor,
                        dimOpacity: dimOpacity,
                        volumeDisplayStyle: volumeDisplayStyle,
                        dirtyRect: dirtyRect,
                        in: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
