import MacToolsPluginKit
import SwiftUI

/// A small drawing of a shape, scaled to fit. Animated, it draws itself on a loop, as Apple's
/// trackpad settings show a gesture.
struct DrawPatternPreview: View {
    let pattern: GesturePattern
    var animated = false

    var body: some View {
        Group {
            if animated {
                TimelineView(.animation) { context in
                    let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8)
                    canvas(progress: min(1, cycle / 1.2))
                }
            } else {
                canvas(progress: 1)
            }
        }
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityHidden(true)
    }

    private func canvas(progress: Double) -> some View {
        Canvas { context, size in
            guard !pattern.isEmpty else { return }
            var points = [CGPoint.zero]
            for vector in pattern { points.append(CGPoint(x: points.last!.x + vector[0], y: points.last!.y + vector[1])) }
            let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!
            let minY = points.map(\.y).min()!, maxY = points.map(\.y).max()!
            let inset = size.width * 0.15
            let scale = min((size.width - inset * 2) / max(maxX - minX, 1), (size.height - inset * 2) / max(maxY - minY, 1))
            let offsetX = (size.width - (maxX - minX) * scale) / 2, offsetY = (size.height - (maxY - minY) * scale) / 2
            var path = Path()
            for (index, point) in points.enumerated() {
                let mapped = CGPoint(x: (point.x - minX) * scale + offsetX, y: (point.y - minY) * scale + offsetY)
                if index == 0 { path.move(to: mapped) } else { path.addLine(to: mapped) }
            }
            let drawn = path.trimmedPath(from: 0, to: progress)
            context.stroke(drawn, with: .color(.teal), style: StrokeStyle(lineWidth: max(2, size.width / 22), lineCap: .round, lineJoin: .round))
            if let end = drawn.currentPoint {
                context.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)), with: .color(.teal))
            }
        }
    }
}
