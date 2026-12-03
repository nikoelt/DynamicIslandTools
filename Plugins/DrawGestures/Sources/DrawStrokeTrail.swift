import AppKit
import QuartzCore

/// Gesturefy's trace: a line that follows the pointer while drawing. The window exists only
/// during a stroke, ignores the mouse and never takes focus.
@MainActor
final class DrawStrokeTrail {
    private var panel: NSPanel?
    private let line = CAShapeLayer()
    private var path = CGMutablePath()
    private var screenFrame: CGRect = .zero
    private var lastLocal: CGPoint = .zero

    init() {
        // Gesturefy's default trace colour (#00aaa0cc) and round strokes.
        line.strokeColor = NSColor(srgbRed: 0, green: 0.667, blue: 0.627, alpha: 0.8).cgColor
        line.fillColor = nil
        line.lineWidth = 6
        line.lineCap = .round
        line.lineJoin = .round
    }

    /// `point` in Quartz (top-left) global coordinates.
    func begin(at point: CGPoint) {
        end()
        let appKitPoint = Self.appKit(point)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(appKitPoint) }) ?? NSScreen.main else { return }
        screenFrame = screen.frame
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.sharingType = .none
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.animationBehavior = .none
        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.addSublayer(line)
        line.frame = view.bounds
        panel.contentView = view
        path = CGMutablePath()
        lastLocal = local(appKitPoint)
        path.move(to: lastLocal)
        line.path = path
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func add(_ point: CGPoint) {
        guard panel != nil else { return }
        lastLocal = local(Self.appKit(point))
        path.addLine(to: lastLocal)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.path = path
        CATransaction.commit()
    }

    func end() {
        panel?.orderOut(nil)
        panel = nil
        line.removeFromSuperlayer()
        line.path = nil
        path = CGMutablePath()
    }

    private func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - screenFrame.minX, y: point.y - screenFrame.minY)
    }

    private static func appKit(_ point: CGPoint) -> CGPoint {
        let height = NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: point.x, y: height - point.y)
    }
}
