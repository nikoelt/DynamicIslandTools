import Foundation

/// Ready-made shapes, built from point paths the way a recorded drawing is, so they match live
/// strokes the same way. Coordinates are y-down, as pointer events are.
enum DrawTemplate: String, CaseIterable, Identifiable {
    case down, up, left, right, cap, cup, letterC, loop, downRight, downLeft, upRight, vShape

    var id: String { rawValue }

    var pattern: GesturePattern {
        var constructor = PatternConstructor()
        for point in points { constructor.addPoint(x: point.x, y: point.y) }
        return constructor.pattern
    }

    private var points: [(x: Double, y: Double)] {
        switch self {
        case .down: return Self.line((0, 0), (0, 200))
        case .up: return Self.line((0, 0), (0, -200))
        case .left: return Self.line((0, 0), (-200, 0))
        case .right: return Self.line((0, 0), (200, 0))
        // ∩: up, over and down, as Gesturefy's "new tab" curve.
        case .cap: return Self.arc(center: (100, 0), radius: 100, from: .pi, to: 2 * .pi)
        case .cup: return Self.arc(center: (100, 0), radius: 100, from: .pi, to: 0)
        // C: from the top right, round the left, ending bottom right.
        case .letterC: return Self.arc(center: (0, 0), radius: 100, from: -.pi / 4, to: -.pi / 4 - 1.5 * .pi)
        // A loop that crosses itself, then carries on down and right.
        case .loop:
            return Self.line((0, 100), (120, -20)) + Self.arc(center: (120, -70), radius: 50, from: .pi / 2, to: .pi / 2 - 2 * .pi)
                + Self.line((120, -20), (240, 100))
        case .downRight: return Self.line((0, 0), (0, 150)) + Self.line((0, 150), (150, 150))
        case .downLeft: return Self.line((0, 0), (0, 150)) + Self.line((0, 150), (-150, 150))
        case .upRight: return Self.line((0, 0), (0, -150)) + Self.line((0, -150), (150, -150))
        case .vShape: return Self.line((0, 0), (100, 180)) + Self.line((100, 180), (200, 0))
        }
    }

    private static func line(_ start: (Double, Double), _ end: (Double, Double), steps: Int = 24) -> [(x: Double, y: Double)] {
        (0...steps).map { i in
            let t = Double(i) / Double(steps)
            return (start.0 + (end.0 - start.0) * t, start.1 + (end.1 - start.1) * t)
        }
    }

    /// Angles in y-down screen space: 0 is right, π/2 is down.
    private static func arc(center: (Double, Double), radius: Double, from start: Double, to end: Double,
                            steps: Int = 48) -> [(x: Double, y: Double)] {
        (0...steps).map { i in
            let angle = start + (end - start) * Double(i) / Double(steps)
            return (center.0 + radius * cos(angle), center.1 + radius * sin(angle))
        }
    }

    /// The user's Zen/Gesturefy set, offered once as a starting point.
    static let starters: [(DrawTemplate, DrawBuiltInAction)] = [
        (.down, .nextTab), (.up, .previousTab), (.cap, .newTabOrWindow), (.loop, .close), (.letterC, .reload),
    ]
}
