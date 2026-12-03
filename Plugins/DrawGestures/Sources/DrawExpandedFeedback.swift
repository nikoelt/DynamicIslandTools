import AppKit
import QuartzCore

/// The gesture's large island moment, in one of two shapes that never read as a notification card:
/// - Stamp: a square out of the island (Face ID / Apple Pay family): the stroke traced large, the
///   candidate's name under it.
/// - Plate: a wide short bar under the island (Silent switch family): stroke tile, name, symbol.
/// It morphs down from the island with the cards' spring as the stroke starts and folds straight
/// back up when the fingers lift; with a system Live Activity attached it
/// hangs detached just below Apple's pill; without the camera island it is a Liquid Glass tile.
@MainActor
final class DrawExpandedFeedback: DrawFeedbackPresenting {
    enum Shape { case stamp, plate }

    private enum Placement { case attached(island: CGRect), detached(below: CGRect), glass(top: CGPoint) }

    let shape: Shape
    private var placement: Placement?
    private var panel: NSPanel?
    private let root = NSView()
    /// The stroke, symbol and text: folds into the island with the shape.
    private let content = NSView()
    /// Holds the content, masked to the shape as it springs, so nothing shows outside the
    /// bubble at any frame of the open or the fold.
    private let clip = NSView()
    private let clipMask = CAShapeLayer()
    private let surface = CAShapeLayer()
    private let strokeLayer = CAShapeLayer()
    private let symbol = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    /// The action name on show, for tests.
    var shownTitle: String { title.stringValue }
    private var glass: NSView?
    private var target: CGRect?
    private var frameOrigin: CGPoint = .zero
    private var points: [CGPoint] = []
    private var action: DrawFeedbackAction?
    private var generation = 0
    private var finishing = false

    init(shape: Shape) {
        self.shape = shape
        root.wantsLayer = true
        surface.fillColor = NSColor.black.cgColor
        root.layer?.addSublayer(surface)
        strokeLayer.fillColor = nil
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
        for label in [title, subtitle] {
            label.lineBreakMode = .byTruncatingTail
            label.alignment = shape == .stamp ? .center : .left
            label.wantsLayer = true
            content.addSubview(label)
        }
        content.addSubview(symbol)
        title.font = .systemFont(ofSize: shape == .stamp ? 15 : 17, weight: .semibold)
        subtitle.font = .systemFont(ofSize: 12, weight: .regular)
    }

    // MARK: API (the same as the compact wings')

    func begin() {
        generation += 1
        finishing = false
        action = nil
        points = []
        // The view is reused: a stroke that matches nothing would otherwise show the last one's name.
        title.stringValue = ""
        subtitle.stringValue = ""
        // The last stroke may still be folding away: this one starts with its content showing.
        strokeLayer.opacity = 1
        symbol.alphaValue = 1
        DrawFold.reset(content)
        let generation = generation
        guard let anchor = DrawIslandGeometry.notchAnchor(),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }),
              // Drawing with the pointer on another display: show it there, not at the notch.
              screen.frame.contains(NSEvent.mouseLocation),
              let desktopTop = NSScreen.screens.first?.frame.maxY else {
            let mouse = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
                placement = .glass(top: CGPoint(x: screen.frame.midX, y: screen.visibleFrame.maxY - 14))
                layout(appearing: true)
            }
            return
        }
        let resting = DrawIslandGeometry.restingIsland(for: anchor)
        let frame = screen.frame
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let agent = NSWorkspace.shared.runningApplications.first(where: DrawIslandAX.isMenuBarAgent)?.processIdentifier
        DrawIslandAX.queue.async {
            let surroundings = DrawIslandAX.surroundings(restingIsland: resting, screen: frame, desktopTop: desktopTop,
                                                         frontPID: front, agentPID: agent)
            let island = surroundings?.island, attachedActivity = surroundings?.systemActivity ?? false
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.generation == generation, !self.finishing else { return }
                    // An expanded system activity, or nothing readable: stay out of the way.
                    guard let island else { return }
                    self.placement = attachedActivity ? .detached(below: island) : .attached(island: island)
                    self.layout(appearing: true)
                }
            }
        }
    }

    func update(points: [CGPoint], action: DrawFeedbackAction?) {
        update(points: points, action: action, detail: nil)
    }

    func update(points: [CGPoint], action: DrawFeedbackAction?, detail: String?) {
        guard !finishing else { return }
        self.points = points
        if action != self.action {
            self.action = action
            swapText(title, to: action?.title ?? "")
            subtitle.stringValue = detail ?? ""
            if panel != nil { layout(appearing: false) }
        }
        drawStroke()
    }

    func end() {
        generation += 1
        finishing = true
        collapse()
    }

    // MARK: Layout

    private func size() -> CGSize {
        switch shape {
        case .stamp:
            let width = min(240, max(168, textWidth(title, extra: 48)))
            return CGSize(width: width, height: 150)
        case .plate:
            let width = min(420, max(340, 16 + 56 + 12 + textWidth(title, extra: 0) + 12 + 28 + 18))
            return CGSize(width: width, height: 72)
        }
    }

    private func textWidth(_ label: NSTextField, extra: CGFloat) -> CGFloat {
        ceil((label.stringValue as NSString).size(withAttributes: [.font: label.font!]).width) + extra
    }

    private func layout(appearing: Bool) {
        guard let placement else { return }
        let size = size()
        var next: CGRect
        var seed: CGRect
        var bodyTop: CGFloat
        switch placement {
        case let .attached(island):
            // Hangs from the island: the top edge is the island's, the body sits below the camera.
            let height = island.height + size.height
            next = CGRect(x: island.midX - size.width / 2, y: island.maxY - height, width: size.width, height: height)
            seed = island
            bodyTop = island.minY
        case let .detached(activity):
            next = CGRect(x: activity.midX - size.width / 2, y: activity.minY - 8 - size.height, width: size.width, height: size.height)
            seed = next.insetBy(dx: next.width / 2 - 1, dy: next.height / 2 - 1)
            bodyTop = next.maxY
        case let .glass(top):
            next = CGRect(x: top.x - size.width / 2, y: top.y - size.height, width: size.width, height: size.height)
            seed = next.insetBy(dx: next.width / 2 - 1, dy: next.height / 2 - 1)
            bodyTop = next.maxY
        }
        let previous = target
        target = next
        let panel = self.panel ?? makePanel()
        let frame = (previous.map { $0.union(next) } ?? next).union(seed).insetBy(dx: -28, dy: -28).integral
        panel.setFrame(frame, display: false)
        frameOrigin = frame.origin
        root.frame = CGRect(origin: .zero, size: frame.size)
        clip.frame = root.bounds
        content.frame = clip.bounds
        let local = next.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let radius: CGFloat = shape == .stamp ? 40 : 28
        let targetPath = CGPath(roundedRect: local, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let fromRect = (previous ?? seed).offsetBy(dx: -frame.minX, dy: -frame.minY)
        let fromRadius = min(radius, fromRect.height / 2, fromRect.width / 2)
        let fromPath = CGPath(roundedRect: fromRect, cornerWidth: fromRadius, cornerHeight: fromRadius, transform: nil)
        if case .glass = placement {
            surface.isHidden = true
            glass?.frame = local
            clip.layer?.mask = nil
        } else {
            clip.layer?.mask = clipMask
            surface.isHidden = false
            spring(from: fromPath, to: targetPath)
        }
        let body = CGRect(x: local.minX, y: local.minY, width: local.width, height: bodyTop - frame.minY - local.minY)
        placeContent(in: body)
        drawStroke()
        if appearing {
            panel.orderFrontRegardless()
            for view in [title, subtitle] { view.alphaValue = 0 }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                title.animator().alphaValue = 1
                subtitle.animator().alphaValue = 1
            }
        }
    }

    private var strokeBox: CGRect = .zero

    private func placeContent(in body: CGRect) {
        let dark = glass == nil
        title.textColor = dark ? .white : .labelColor
        subtitle.textColor = dark ? NSColor.white.withAlphaComponent(0.6) : .secondaryLabelColor
        switch shape {
        case .stamp:
            strokeBox = CGRect(x: body.midX - 48, y: body.minY + 44, width: 96, height: 72)
            strokeLayer.lineWidth = 4
            symbol.frame = CGRect(x: body.midX - 22, y: strokeBox.midY - 22, width: 44, height: 44)
            title.frame = CGRect(x: body.minX + 10, y: body.minY + 14, width: body.width - 20, height: 20)
            subtitle.isHidden = true
        case .plate:
            strokeBox = CGRect(x: body.minX + 16, y: body.midY - 18, width: 56, height: 36)
            strokeLayer.lineWidth = 3
            symbol.frame = CGRect(x: body.maxX - 18 - 28, y: body.midY - 14, width: 28, height: 28)
            let textX = strokeBox.maxX + 12, textWidth = symbol.frame.minX - 12 - textX
            let hasSubtitle = !subtitle.stringValue.isEmpty
            title.frame = CGRect(x: textX, y: body.midY - (hasSubtitle ? 2 : 11), width: textWidth, height: 22)
            subtitle.frame = CGRect(x: textX, y: body.midY - 18, width: textWidth, height: 16)
            subtitle.isHidden = !hasSubtitle
            if !finishing { setSymbol(action?.symbol ?? "scribble"); symbol.alphaValue = 1 }
        }
    }

    private func drawStroke() {
        strokeLayer.strokeColor = DrawGestureFeedback.tint.cgColor
        guard points.count > 1, strokeBox.width > 0 else { strokeLayer.path = nil; return }
        let xs = points.map(\.x), ys = points.map(\.y)
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let scale = min(strokeBox.width / max(maxX - minX, 1), strokeBox.height / max(maxY - minY, 1))
        let offsetX = strokeBox.minX + (strokeBox.width - (maxX - minX) * scale) / 2
        let offsetY = strokeBox.minY + (strokeBox.height - (maxY - minY) * scale) / 2
        let path = CGMutablePath()
        for (index, point) in points.enumerated() {
            let mapped = CGPoint(x: offsetX + (point.x - minX) * scale, y: offsetY + (maxY - point.y) * scale)
            if index == 0 { path.move(to: mapped) } else { path.addLine(to: mapped) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strokeLayer.path = path
        CATransaction.commit()
    }

    // MARK: Motion

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        // Never in a screenshot or recording, least of all one the gesture itself takes.
        panel.sharingType = .none
        // Under the notification cards (+2), over app windows; the system island draws over the
        // shape's top, which is the island itself.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = root
        if case .glass = placement {
            let effect: NSView
            if #available(macOS 26.0, *) {
                let glassView = NSGlassEffectView()
                glassView.cornerRadius = shape == .stamp ? 40 : 28
                effect = glassView
            } else {
                let blur = NSVisualEffectView()
                blur.material = .hudWindow
                blur.state = .active
                blur.wantsLayer = true
                blur.layer?.cornerRadius = shape == .stamp ? 40 : 28
                effect = blur
            }
            root.addSubview(effect, positioned: .below, relativeTo: nil)
            glass = effect
            panel.appearance = nil
        }
        symbol.contentTintColor = DrawGestureFeedback.tint
        symbol.isHidden = shape == .stamp
        self.panel = panel
        return panel
    }

    private func setSymbol(_ name: String) {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "scribble", accessibilityDescription: nil) else { return }
        let configured = image.withSymbolConfiguration(.init(pointSize: shape == .stamp ? 38 : 22, weight: .semibold)) ?? image
        if #available(macOS 14.0, *), symbol.image != nil {
            symbol.setSymbolImage(configured, contentTransition: .replace)
        } else {
            symbol.image = configured
        }
        symbol.contentTintColor = DrawGestureFeedback.tint
    }

    private func swapText(_ label: NSTextField, to text: String) {
        guard label.stringValue != text else { return }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = label.layer {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.18
            layer.add(fade, forKey: "swap")
        }
        label.stringValue = text
    }

    private func spring(from: CGPath, to: CGPath) {
        let spring = CASpringAnimation(keyPath: "path")
        spring.fromValue = from
        spring.toValue = to
        spring.mass = 1; spring.stiffness = 220; spring.damping = 24
        spring.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.01 : spring.settlingDuration
        surface.path = to
        surface.add(spring, forKey: "path")
        clipMask.path = to
        clipMask.add(spring, forKey: "path")
    }

    /// Folds back into the island (or into its centre, detached and on glass).
    private func collapse() {
        guard let panel, let target else { self.panel?.orderOut(nil); self.panel = nil; return }
        self.panel = nil
        self.target = nil
        let local = target.offsetBy(dx: -frameOrigin.x, dy: -frameOrigin.y)
        var end = local.insetBy(dx: local.width / 2 - 1, dy: local.height / 2 - 1)
        if case let .attached(island) = placement { end = island.offsetBy(dx: -frameOrigin.x, dy: -frameOrigin.y) }
        placement = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            title.animator().alphaValue = 0
            subtitle.animator().alphaValue = 0
            symbol.animator().alphaValue = 0
        }
        strokeLayer.opacity = 0
        let radius = min(end.height / 2, end.width / 2)
        let glassView = glass
        glass = nil
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                glassView?.removeFromSuperview()
                guard self.panel == nil else { return }
                DrawFold.reset(self.content)
                self.strokeLayer.opacity = 1
                for view in [self.title, self.subtitle, self.symbol] { view.alphaValue = 1 }
            }
        }
        if glassView != nil {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; glassView?.animator().alphaValue = 0 }
        }
        spring(from: surface.path ?? CGPath(rect: local, transform: nil),
               to: CGPath(roundedRect: end, cornerWidth: radius, cornerHeight: radius, transform: nil))
        DrawFold.animate(content, from: local, to: end, stiffness: 220)
        CATransaction.commit()
    }
}
