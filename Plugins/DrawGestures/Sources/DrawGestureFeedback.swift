import AppKit
import QuartzCore

/// The three island displays share one timeline: open as the stroke starts, follow it, and fold
/// back into the island the moment the fingers lift. Nothing plays after the release: the action
/// is already happening, and the island must not hold the eye while it does.
@MainActor
protocol DrawFeedbackPresenting: AnyObject {
    func begin()
    func update(points: [CGPoint], action: DrawFeedbackAction?)
    /// The stroke ended (run, no match or cancelled alike): fold back now.
    func end()
}

/// What the gesture will run, as the island shows it.
struct DrawFeedbackAction: Equatable {
    let symbol: String
    let title: String
}

/// The gesture's own moment at the camera island, in the family of iPhone's Silent switch and Apple
/// Pay: the stroke being drawn on the leading side, the action's symbol and name on the trailing
/// side. Where a system Live Activity holds
/// the island it is a detached bubble with the symbol alone, as macOS shows a second activity.
/// Macs without the camera island get the same layout in a Liquid Glass capsule at the top.
@MainActor
final class DrawGestureFeedback: DrawFeedbackPresenting {
    static let tint = NSColor(srgbRed: 0.365, green: 0.792, blue: 0.647, alpha: 1)

    private enum Style { case island(island: CGRect, surroundings: DrawIslandSurroundings), glass(top: CGPoint) }

    private var style: Style?
    private var panel: NSPanel?
    private let root = NSView()
    /// The stroke, symbol and name: folds into the island with the shape.
    private let content = NSView()
    /// Holds the content, masked to the capsule as it springs, so nothing shows outside it at any
    /// frame of the open or the fold.
    private let clip = NSView()
    private let clipMask = CAShapeLayer()
    private let shape = CAShapeLayer()
    private let strokeLayer = CAShapeLayer()
    private let symbol = NSImageView()
    private let label = NSTextField(labelWithString: "")
    /// The action name on show, for tests.
    var shownTitle: String { label.stringValue }
    private var glass: NSView?
    private var capsule: CGRect?
    private var action: DrawFeedbackAction?
    private var points: [CGPoint] = []
    private var generation = 0
    private var finishing = false

    init() {
        root.wantsLayer = true
        shape.fillColor = NSColor.black.cgColor
        root.layer?.addSublayer(shape)
        strokeLayer.fillColor = nil
        strokeLayer.lineWidth = 2.5
        strokeLayer.lineCap = .round
        strokeLayer.lineJoin = .round
        content.wantsLayer = true
        clip.wantsLayer = true
        clipMask.fillColor = NSColor.black.cgColor
        clip.layer?.mask = clipMask
        root.addSubview(clip)
        clip.addSubview(content)
        content.layer?.addSublayer(strokeLayer)
        symbol.imageScaling = .scaleProportionallyUpOrDown
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        content.addSubview(symbol)
        content.addSubview(label)
    }

    /// A stroke started: measure where the moment may go (off the main thread), then show it.
    func begin() {
        generation += 1
        finishing = false
        action = nil
        points = []
        // The view is reused: a stroke that matches nothing would otherwise show the last one's name.
        label.stringValue = ""
        setSymbol("scribble", animated: false)
        // The last stroke may still be folding away: this one starts with its content showing.
        symbol.alphaValue = 1
        label.alphaValue = 1
        strokeLayer.opacity = 1
        DrawFold.reset(content)
        let generation = generation
        guard let anchor = DrawIslandGeometry.notchAnchor(),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }),
              // Drawing with the pointer on another display: show it there, not at the notch.
              screen.frame.contains(NSEvent.mouseLocation),
              let desktopTop = NSScreen.screens.first?.frame.maxY else {
            beginGlass()
            return
        }
        let resting = DrawIslandGeometry.restingIsland(for: anchor)
        let frame = screen.frame
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let agent = NSWorkspace.shared.runningApplications.first(where: DrawIslandAX.isMenuBarAgent)?.processIdentifier
        DrawIslandAX.queue.async {
            let surroundings = DrawIslandAX.surroundings(restingIsland: resting, screen: frame, desktopTop: desktopTop,
                                                         frontPID: front, agentPID: agent)
            let carried = SurroundingsBox(value: surroundings)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.generation == generation, !self.finishing else { return }
                    // Unknown or full surroundings: skip the island rather than cover anything.
                    guard let surroundings = carried.value else { return }
                    self.style = .island(island: surroundings.island, surroundings: surroundings)
                    self.relayout(appearing: true)
                }
            }
        }
    }

    private func beginGlass() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        style = .glass(top: CGPoint(x: screen.frame.midX, y: screen.visibleFrame.maxY - 14))
        relayout(appearing: true)
    }

    /// The stroke so far (Quartz, top-left points) and what it would run now.
    func update(points: [CGPoint], action: DrawFeedbackAction?) {
        guard !finishing else { return }
        self.points = points
        if action != self.action {
            let changedWidth = action?.title != self.action?.title
            self.action = action
            setSymbol(action?.symbol ?? "scribble", animated: true)
            label.stringValue = action?.title ?? ""
            if changedWidth { relayout(appearing: false) }
        }
        drawStroke()
    }

    func end() {
        generation += 1
        finishing = true
        hide()
    }

    // MARK: Layout

    private var labelWidth: CGFloat {
        guard !label.stringValue.isEmpty else { return 0 }
        return min(150, ceil((label.stringValue as NSString).size(withAttributes: [.font: label.font!]).width))
    }

    private func relayout(appearing: Bool) {
        guard let style else { return }
        let strokeWidth: CGFloat = 40, symbolSize: CGFloat = 18
        let trailingFull = 10 + symbolSize + (labelWidth > 0 ? 7 + labelWidth : 0) + 14
        var next: CGRect
        var detached = false
        var showsStroke = true, showsLabel = labelWidth > 0
        switch style {
        case let .island(island, surroundings):
            let clearance: CGFloat = 6
            let leftFree = island.minX - surroundings.leftLimit - clearance
            let rightFree = surroundings.rightLimit - island.maxX - clearance
            if surroundings.systemActivity {
                // A system activity holds the island: the symbol alone, in a bubble beside it.
                let size = island.height, gap: CGFloat = 8
                if rightFree >= gap + size { next = CGRect(x: island.maxX + gap, y: island.minY, width: size, height: size) }
                else if leftFree >= gap + size { next = CGRect(x: island.minX - gap - size, y: island.minY, width: size, height: size) }
                else { hide(); return }
                detached = true; showsStroke = false; showsLabel = false
            } else {
                var trailing = trailingFull
                if rightFree < trailing { trailing = 10 + symbolSize + 10; showsLabel = false }
                guard rightFree >= trailing else { hide(); return }
                let leading: CGFloat = leftFree >= strokeWidth + 8 ? strokeWidth + 8 : 0
                showsStroke = leading > 0
                next = CGRect(x: island.minX - leading, y: island.minY,
                              width: island.width + leading + trailing, height: island.height)
            }
        case let .glass(top):
            let height: CGFloat = 40
            let width = 12 + strokeWidth + trailingFull
            next = CGRect(x: top.x - width / 2, y: top.y - height, width: width, height: height)
        }
        let previous = capsule
        capsule = next
        let panel = self.panel ?? makePanel()
        let frame = (previous.map { $0.union(next) } ?? next).insetBy(dx: -24, dy: -8).integral
        panel.setFrame(frame, display: false)
        root.frame = CGRect(origin: .zero, size: frame.size)
        clip.frame = root.bounds
        content.frame = clip.bounds
        glass?.frame = next.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let local = next.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let target = CGPath(roundedRect: local, cornerWidth: local.height / 2, cornerHeight: local.height / 2, transform: nil)
        var from = target
        if let previous {
            let old = previous.offsetBy(dx: -frame.minX, dy: -frame.minY)
            from = CGPath(roundedRect: old, cornerWidth: old.height / 2, cornerHeight: old.height / 2, transform: nil)
        } else if case let .island(island, _) = style, !detached {
            let seed = island.offsetBy(dx: -frame.minX, dy: -frame.minY)
            from = CGPath(roundedRect: seed, cornerWidth: seed.height / 2, cornerHeight: seed.height / 2, transform: nil)
        } else {
            let seed = local.insetBy(dx: local.width / 2 - 1, dy: local.height / 2 - 1)
            from = CGPath(roundedRect: seed, cornerWidth: 1, cornerHeight: 1, transform: nil)
        }
        if case .glass = style {
            shape.isHidden = true
            clip.layer?.mask = nil
        } else {
            shape.isHidden = false
            clip.layer?.mask = clipMask
            springPath(from: from, to: target)
        }

        // Content: stroke on the leading edge, symbol and name on the trailing edge.
        let islandLocal: CGRect
        if case let .island(island, _) = style { islandLocal = island.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        else { islandLocal = CGRect(x: local.minX + 12 + strokeWidth, y: local.minY, width: 0, height: local.height) }
        strokeBox = showsStroke ? CGRect(x: local.minX + 12, y: local.midY - 10, width: strokeWidth - 8, height: 20) : .zero
        strokeLayer.isHidden = !showsStroke
        let symbolX = detached ? local.midX - symbolSize / 2 : islandLocal.maxX + 10
        symbol.frame = CGRect(x: symbolX.rounded(), y: (local.midY - symbolSize / 2).rounded(), width: symbolSize, height: symbolSize)
        label.isHidden = !showsLabel
        label.frame = CGRect(x: symbol.frame.maxX + 7, y: (local.midY - 9).rounded(), width: labelWidth + 2, height: 18)
        label.textColor = glass == nil ? .white : .labelColor
        drawStroke()
        if appearing {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 1 }
        }
    }

    private var strokeBox: CGRect = .zero

    private func drawStroke() {
        strokeLayer.strokeColor = Self.tint.cgColor
        guard strokeBox.width > 0, points.count > 1 else { strokeLayer.path = nil; return }
        let xs = points.map(\.x), ys = points.map(\.y)
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let scale = min(strokeBox.width / max(maxX - minX, 1), strokeBox.height / max(maxY - minY, 1))
        let offsetX = strokeBox.minX + (strokeBox.width - (maxX - minX) * scale) / 2
        let offsetY = strokeBox.minY + (strokeBox.height - (maxY - minY) * scale) / 2
        let path = CGMutablePath()
        for (index, point) in points.enumerated() {
            // Quartz is y-down; the layer is y-up.
            let mapped = CGPoint(x: offsetX + (point.x - minX) * scale, y: offsetY + (maxY - point.y) * scale)
            if index == 0 { path.move(to: mapped) } else { path.addLine(to: mapped) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strokeLayer.path = path
        CATransaction.commit()
    }

    // MARK: Pieces

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        // Never in a screenshot or recording, least of all one the gesture itself takes.
        panel.sharingType = .none
        // The level of the island's other wings: the system island draws over the capsule's middle,
        // and notification cards draw over all of it.
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = root
        if case .glass = style {
            let effect: NSView
            if #available(macOS 26.0, *) {
                let glassView = NSGlassEffectView()
                glassView.cornerRadius = 20
                effect = glassView
            } else {
                let blur = NSVisualEffectView()
                blur.material = .hudWindow
                blur.state = .active
                blur.wantsLayer = true
                blur.layer?.cornerRadius = 20
                effect = blur
            }
            root.addSubview(effect, positioned: .below, relativeTo: nil)
            glass = effect
            panel.appearance = nil
        }
        symbol.contentTintColor = Self.tint
        setSymbol("scribble", animated: false)
        self.panel = panel
        return panel
    }

    private func setSymbol(_ name: String, animated: Bool) {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage(systemSymbolName: "scribble", accessibilityDescription: nil) else { return }
        let configured = image.withSymbolConfiguration(.init(pointSize: 16, weight: .semibold)) ?? image
        if animated, #available(macOS 14.0, *) {
            symbol.setSymbolImage(configured, contentTransition: .replace)
        } else {
            symbol.image = configured
        }
        symbol.contentTintColor = Self.tint
    }

    private func springPath(from: CGPath, to: CGPath) {
        let spring = CASpringAnimation(keyPath: "path")
        spring.fromValue = from
        spring.toValue = to
        spring.mass = 1; spring.stiffness = 260; spring.damping = 24
        spring.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.01 : spring.settlingDuration
        shape.path = to
        shape.add(spring, forKey: "path")
        clipMask.path = to
        clipMask.add(spring, forKey: "path")
    }

    /// Folds back: the wings shrink into the island (or, detached and on glass, into their centre)
    /// while the content fades, with the same spring that opened them.
    private func hide() {
        let style = self.style
        self.style = nil
        let capsule = self.capsule
        self.capsule = nil
        guard let panel else { return }
        self.panel = nil
        let glassView = glass
        glass = nil
        let origin = panel.frame.origin
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            symbol.animator().alphaValue = 0
            label.animator().alphaValue = 0
            glassView?.animator().alphaValue = 0
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        strokeLayer.opacity = 0
        CATransaction.commit()
        guard let capsule, glassView == nil else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                MainActor.assumeIsolated { self?.hidden(panel, glass: glassView) }
            }
            return
        }
        let local = capsule.offsetBy(dx: -origin.x, dy: -origin.y)
        var end = local.insetBy(dx: local.width / 2 - local.height / 2, dy: 0)
        if case let .island(island, surroundings) = style, !surroundings.systemActivity {
            end = island.offsetBy(dx: -origin.x, dy: -origin.y)
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.hidden(panel, glass: glassView) }
        }
        springPath(from: shape.path ?? CGPath(rect: local, transform: nil),
                   to: CGPath(roundedRect: end, cornerWidth: end.height / 2, cornerHeight: end.height / 2, transform: nil))
        DrawFold.animate(content, from: local, to: end, stiffness: 260)
        CATransaction.commit()
    }

    private func hidden(_ panel: NSPanel, glass glassView: NSView?) {
        panel.orderOut(nil)
        glassView?.removeFromSuperview()
        // A new stroke may already be showing: its content stays as it is.
        guard self.panel == nil else { return }
        DrawFold.reset(content)
        symbol.alphaValue = 1
        label.alphaValue = 1
        strokeLayer.opacity = 1
    }
}

/// The content's part of the fold: everything inside the shape shrinks into the island with it,
/// on the same spring, so nothing is left hanging outside the shrinking shape.
@MainActor
enum DrawFold {
    static let key = "fold"

    static func animate(_ content: NSView, from: CGRect, to: CGRect, stiffness: CGFloat) {
        guard let layer = content.layer, from.width > 0, from.height > 0 else { return }
        let sx = max(to.width / from.width, 0.01), sy = max(to.height / from.height, 0.01)
        let anchor = CGPoint(x: layer.bounds.width * layer.anchorPoint.x, y: layer.bounds.height * layer.anchorPoint.y)
        let tx = (to.minX - anchor.x) - sx * (from.minX - anchor.x)
        let ty = (to.minY - anchor.y) - sy * (from.minY - anchor.y)
        let target = CATransform3DConcat(CATransform3DMakeScale(sx, sy, 1), CATransform3DMakeTranslation(tx, ty, 0))
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = CATransform3DIdentity
        spring.toValue = target
        spring.mass = 1; spring.stiffness = stiffness; spring.damping = 24
        spring.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.01 : spring.settlingDuration
        spring.fillMode = .forwards
        spring.isRemovedOnCompletion = false
        layer.add(spring, forKey: key)
    }

    static func reset(_ content: NSView) {
        content.layer?.removeAnimation(forKey: key)
    }
}

/// Carries a measurement from the AX queue to the main thread.
private struct SurroundingsBox: @unchecked Sendable {
    let value: DrawIslandSurroundings?
}
