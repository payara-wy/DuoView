// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import Foundation

/// How far each part of the menu bar icon has appeared at launch. 0 = hidden, 1 = in place;
/// springs go slightly past 1 before they settle.
struct LaunchAnimation: Equatable {
    static let duration = 1.4
    static let cpuBarStart = 0.75, memoryBarStart = 0.87

    let time: Double

    var track: CGFloat { sweep(from: 0, over: 0.6) }
    var level: CGFloat { sweep(from: 0.12, over: 0.8) }
    /// No bounce: it sits at the very top, where going past 1 would be cut off.
    var power: CGFloat { sweep(from: 0.5, over: 0.5) }
    /// 1 is the dot, 2 and 3 are the arcs above it.
    func wifi(_ bar: Int) -> CGFloat { spring(from: 0.2 + 0.12 * Double(bar)) }
    func volume(_ dot: Int) -> CGFloat { spring(from: 0.6 + 0.07 * Double(dot)) }

    /// Quick start, long gentle stop.
    private func sweep(from start: Double, over length: Double) -> CGFloat {
        let t = min(max((time - start) / length, 0), 1)
        return 1 - pow(1 - t, 4)
    }

    private func spring(from start: Double) -> CGFloat {
        let t = time - start
        return t <= 0 ? 0 : 1 - exp(-9 * t) * cos(13 * t)
    }
}
