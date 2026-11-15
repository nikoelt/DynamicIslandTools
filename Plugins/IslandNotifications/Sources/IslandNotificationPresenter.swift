import AppKit
import QuartzCore
import MacToolsPluginKit

@MainActor
final class IslandNotificationPresenter {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private(set) var window: NSPanel?
    private var surface: NotchMorphView?
    private var splitSurface: IslandSplitMorphView?
    private var splitGeometry: IslandSplitGeometry?
    private var reduceMotion = false
    private var animationRevision = 0
    private var card: IslandNotificationCard?
    private var model = NotchMorphModel()
    private var metrics: NotchMorphMetrics?
    private var link: CADisplayLink?
    private let target = NotchDisplayLinkTarget()
    private var timestamp: CFTimeInterval?
    private var completion: (() -> Void)?
    private let localization: PluginLocalization
    var onHoverChange: (() -> Void)?
    var isHovered: Bool { card?.isHovered ?? false }

    init(localization: PluginLocalization) {
        self.localization = localization
        target.onFrame = { [weak self] in self?.step($0) }
    }

    func present(_ notification: IslandNotification, anchor: CGRect, activity: CGRect? = nil, waiting: Int,
                 onOpen: @escaping () -> Void, onClose: @escaping () -> Void) {
        hide()
        // iOS-style pill: "now" beside the camera, the title line just below it.
        let housing = NotchMorphMetrics(anchor: anchor, contentSize: .zero, contentTopInset: 0)
        let islandCenter = housing.housingOffset + housing.housingSize.height / 2
        let islandBottom = housing.housingOffset + housing.housingSize.height
        let size = CGSize(width: IslandNotificationCard.Layout.width,
                          height: IslandNotificationCard.Layout.height(islandBottom: islandBottom,
                                                                       title: notification.title, body: notification.body))
        var metrics = NotchMorphMetrics(anchor: anchor, contentSize: size, contentTopInset: 0)
        // One-line notifications keep the compact pill; longer ones use the expanded island shape.
        metrics.staysPill = IslandNotificationCard.Layout.fitsOneLine(title: notification.title, body: notification.body)
        self.metrics = metrics
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        splitGeometry = activity.map {
            var geometry = IslandSplitGeometry(activity: $0, expandedSize: metrics.expandedSize)
            geometry.staysPill = metrics.staysPill
            return geometry
        }
        let card = IslandNotificationCard(notification: notification, localization: localization,
                                          islandCenter: islandCenter, islandBottom: islandBottom,
                                          onOpen: onOpen, onClose: onClose, onHoverChange: { [weak self] in self?.onHoverChange?() })
        card.updateCount(waiting)
        self.card = card
        let root: NSView
        if splitGeometry != nil {
            let split = IslandSplitMorphView(content: card)
            splitSurface = split
            root = split
        } else {
            let surface = NotchMorphView(content: card)
            self.surface = surface
            root = surface
        }
        let panel = Panel(contentRect: splitGeometry?.windowFrame ?? metrics.windowFrame, styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // The system island composites above app windows at every tested level.
        // Split geometry starts behind it and emerges below its bottom edge.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.contentView = root
        panel.appearance = NSAppearance(named: .darkAqua)
        self.window = panel
        model = NotchMorphModel()
        render()
        panel.orderFrontRegardless()
        expand(true)
    }

    func updateCount(_ count: Int) { card?.updateCount(count) }
    func refreshLocalization() { card?.refreshLocalization() }

    func announce(_ notification: IslandNotification) {
        guard let card else { return }
        NSAccessibility.post(element: card, notification: .announcementRequested, userInfo: [
            .announcement: [notification.appName, notification.title, notification.body].compactMap { $0 }.joined(separator: ". "),
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    func dismiss(completion: @escaping () -> Void) {
        guard window != nil else { completion(); return }
        self.completion = completion
        window?.ignoresMouseEvents = true
        expand(false)
    }

    func hide() {
        link?.invalidate(); link = nil; timestamp = nil
        window?.orderOut(nil)
        surface?.releaseContent()
        splitSurface?.releaseContent()
        splitSurface = nil; splitGeometry = nil
        window = nil; surface = nil; card = nil; completion = nil
    }

    isolated deinit { hide() }

    private func expand(_ expanded: Bool) {
        animationRevision += 1
        let revision = animationRevision
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.target = expanded ? 1 : 0
        if reduceMotion, splitGeometry != nil, let panel = window {
            model.snapToTarget(); render()
            panel.alphaValue = expanded ? 0 : 1
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = expanded ? 1 : 0
            } completionHandler: { [weak self, weak panel] in
                Task { @MainActor in
                    guard let self, let panel, self.window === panel, self.animationRevision == revision else { return }
                    self.finish()
                }
            }
        } else if reduceMotion {
            model.snapToTarget(); render(); finish()
        } else if link == nil, let root = window?.contentView {
            let link = root.displayLink(target: target, selector: #selector(NotchDisplayLinkTarget.step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    private func step(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let elapsed = timestamp.map { now - $0 } ?? (link.targetTimestamp - link.timestamp)
        timestamp = now
        model.advance(by: min(max(elapsed, 0), 1.0 / 30.0))
        render(); finish()
    }

    private func render() {
        guard let metrics else { return }
        if let splitGeometry {
            splitSurface?.apply(model: model, geometry: splitGeometry, contentSize: metrics.contentSize, reduceMotion: reduceMotion)
        } else { surface?.apply(model: model, metrics: metrics) }
    }

    private func finish() {
        guard model.isSettled else { return }
        model.snapToTarget(); render()
        link?.invalidate(); link = nil; timestamp = nil
        if model.target == 0, let completion {
            hide(); completion()
        }
    }
}

@MainActor
private final class IslandNotificationCard: NSView {
    /// iOS notification pill, adapted to the Mac island: icon on the left, "now" beside the
    /// camera, then one line with the bold title and grey message below the camera.
    enum Layout {
        static let width: CGFloat = 450
        static let iconSize: CGFloat = 46
        static let iconToText: CGFloat = 12
        static let metaHeight: CGFloat = 16
        static let lineHeight: CGFloat = 19
        static let belowIsland: CGFloat = 2
        static let badgeSize: CGFloat = 18

        /// The two text lines form one block: "now" sits low beside the camera and the title
        /// line starts just below it. The pill is as tall as that block plus equal padding
        /// above and below, so the block and the icon are centred and the icon is concentric
        /// with the pill's round end.
        static func metaTop(islandBottom: CGFloat) -> CGFloat { islandBottom - metaHeight - 1 }
        static func lineTop(islandBottom: CGFloat) -> CGFloat { islandBottom + belowIsland }
        static var metaFont: NSFont { NSFont.systemFont(ofSize: 12, weight: .semibold) }
        static var titleFont: NSFont { NSFont.systemFont(ofSize: 14, weight: .semibold) }
        static var bodyFont: NSFont { NSFont.systemFont(ofSize: 14, weight: .regular) }

        static let bodyGap: CGFloat = 3
        static let maxBodyLines = 4
        static let bottomPadding: CGFloat = 18
        static let approxTextLeading: CGFloat = 20 + 46 + 12

        /// True when "Title  Message" fits the single pill line next to the close button.
        static func fitsOneLine(title: String, body: String) -> Bool {
            let available = width - approxTextLeading - 22
            let titleWidth = (title as NSString).size(withAttributes: [.font: titleFont]).width
            let bodyText = body.replacingOccurrences(of: "\n", with: " ")
            let bodyWidth = bodyText.isEmpty ? 0 : ("  " + bodyText as NSString).size(withAttributes: [.font: bodyFont]).width
            return ceil(titleWidth + bodyWidth) <= available
        }

        static var bodyWidth: CGFloat { width - (20 + 46 + 14) - 22 }

        static func bodyHeight(_ body: String) -> CGFloat {
            guard !body.isEmpty else { return 0 }
            let line = ceil(bodyFont.ascender - bodyFont.descender + bodyFont.leading)
            let measured = (body as NSString).boundingRect(
                with: CGSize(width: bodyWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: bodyFont]).height
            return min(ceil(measured), line * CGFloat(maxBodyLines))
        }

        static func height(islandBottom: CGFloat, title: String, body: String) -> CGFloat {
            if fitsOneLine(title: title, body: body) { return height(islandBottom: islandBottom) }
            let bodyBlock = body.isEmpty ? 0 : bodyGap + bodyHeight(body)
            return lineTop(islandBottom: islandBottom) + lineHeight + bodyBlock + bottomPadding
        }

        static func height(islandBottom: CGFloat) -> CGFloat {
            let blockBottom = lineTop(islandBottom: islandBottom) + lineHeight
            return blockBottom + metaTop(islandBottom: islandBottom)
        }
    }

    private let onOpen: () -> Void
    private let onClose: () -> Void
    private let onHoverChange: () -> Void
    private let localization: PluginLocalization
    private let islandCenter: CGFloat
    private let islandBottom: CGFloat
    private let icon = NSImageView()
    private let now = NSTextField(labelWithString: "")
    private let line = NSTextField(labelWithString: "")
    private let bodyField = NSTextField(wrappingLabelWithString: "")
    private let singleLine: Bool
    private let close = NSButton()
    private let count = NSTextField(labelWithString: "")
    private(set) var isHovered = false
    private var tracking: NSTrackingArea?
    private var waiting = 0

    override var isFlipped: Bool { true }

    init(notification: IslandNotification, localization: PluginLocalization,
         islandCenter: CGFloat, islandBottom: CGFloat,
         onOpen: @escaping () -> Void, onClose: @escaping () -> Void, onHoverChange: @escaping () -> Void) {
        self.onHoverChange = onHoverChange
        self.onOpen = onOpen; self.onClose = onClose; self.localization = localization
        self.islandCenter = islandCenter; self.islandBottom = islandBottom
        singleLine = Layout.fitsOneLine(title: notification.title, body: notification.body)
        super.init(frame: CGRect(x: 0, y: 0, width: Layout.width,
                                 height: Layout.height(islandBottom: islandBottom, title: notification.title, body: notification.body)))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel([notification.appName, notification.title, notification.body]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". "))
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: localization.string("card.open", defaultValue: "打开通知"), handler: { onOpen(); return true }),
            NSAccessibilityCustomAction(name: localization.string("card.close", defaultValue: "关闭通知"), handler: { onClose(); return true }),
        ])

        if let appIcon = notification.appIcon {
            icon.image = appIcon
        } else {
            icon.image = NSImage(systemSymbolName: "bell.fill", accessibilityDescription: nil)
            icon.symbolConfiguration = .init(pointSize: 20, weight: .semibold)
            icon.contentTintColor = .white
        }
        icon.imageScaling = .scaleProportionallyUpOrDown

        let relative = RelativeDateTimeFormatter()
        relative.locale = PluginRuntimeLocalization.locale
        relative.dateTimeStyle = .named
        // The small tinted line names the sending app (the banner is always "now" while shown).
        now.stringValue = notification.appName ?? relative.localizedString(fromTimeInterval: 0)
        now.lineBreakMode = .byTruncatingTail
        now.font = Layout.metaFont
        now.textColor = Self.accent(from: notification.appIcon)
        count.font = Layout.metaFont
        count.textColor = NSColor.white.withAlphaComponent(0.5)
        count.alignment = .right

        // Title in bold, message in grey, on one truncating line like iOS.
        let text = NSMutableAttributedString(string: notification.title, attributes: [
            .font: Layout.titleFont, .foregroundColor: NSColor.white,
        ])
        if !notification.body.isEmpty {
            let oneLine = notification.body.replacingOccurrences(of: "\n", with: " ")
            text.append(NSAttributedString(string: (notification.title.isEmpty ? "" : "  ") + oneLine, attributes: [
                .font: Layout.bodyFont, .foregroundColor: NSColor.white.withAlphaComponent(0.55),
            ]))
        }
        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingTail
        text.addAttribute(.paragraphStyle, value: truncating, range: NSRange(location: 0, length: text.length))
        line.attributedStringValue = text
        if !singleLine {
            // Expanded layout: bold title on its own line, message wrapped below it.
            line.attributedStringValue = NSAttributedString(string: notification.title, attributes: [
                .font: Layout.titleFont, .foregroundColor: NSColor.white, .paragraphStyle: truncating,
            ])
            bodyField.stringValue = notification.body
            bodyField.font = Layout.bodyFont
            bodyField.textColor = NSColor.white.withAlphaComponent(0.7)
            bodyField.maximumNumberOfLines = Layout.maxBodyLines
            bodyField.lineBreakMode = .byWordWrapping
            bodyField.cell?.wraps = true
            bodyField.cell?.truncatesLastVisibleLine = true
            bodyField.isHidden = notification.body.isEmpty
        }
        line.lineBreakMode = .byTruncatingTail
        line.maximumNumberOfLines = 1
        line.toolTip = [notification.title, notification.body].filter { !$0.isEmpty }.joined(separator: "\n")

        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: localization.string("card.close", defaultValue: "关闭通知"))
        // macOS-style close badge: small, on the icon's top-left corner, only while hovered.
        close.symbolConfiguration = .init(pointSize: 7.5, weight: .heavy)
        close.contentTintColor = NSColor.white.withAlphaComponent(0.9)
        close.isBordered = false; close.target = self; close.action = #selector(dismissCard)
        close.wantsLayer = true
        close.layer?.cornerRadius = Layout.badgeSize / 2
        close.layer?.backgroundColor = NSColor(white: 0.24, alpha: 1).cgColor
        close.layer?.borderWidth = 0.5
        close.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        close.alphaValue = 0
        close.setAccessibilityLabel(localization.string("card.close", defaultValue: "关闭通知"))
        close.toolTip = localization.string("card.close", defaultValue: "关闭通知")
        for view in [icon, now, count, line, bodyField, close] as [NSView] { addSubview(view) }
        layoutCard()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// A readable accent from the app icon's most saturated colour (Messages green, Reminders red).
    private static func accent(from image: NSImage?) -> NSColor {
        let fallback = NSColor.systemGreen
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return fallback }
        let side = 12
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return fallback }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var best: (score: CGFloat, color: NSColor)?
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] > 200 {
            let color = NSColor(srgbRed: CGFloat(pixels[index]) / 255, green: CGFloat(pixels[index + 1]) / 255,
                                blue: CGFloat(pixels[index + 2]) / 255, alpha: 1)
            let score = color.saturationComponent * color.brightnessComponent
            if score > (best?.score ?? 0.25) { best = (score, color) }
        }
        guard let color = best?.color else { return fallback }
        return NSColor(hue: color.hueComponent, saturation: min(color.saturationComponent, 0.8),
                       brightness: max(color.brightnessComponent, 0.85), alpha: 1)
    }

    private func layoutCard() {
        let height = singleLine ? bounds.height : Layout.height(islandBottom: islandBottom)
        let inset = (height - Layout.iconSize) / 2
        // macOS icons carry ~10% transparent padding; enlarge the frame so the artwork reads
        // like an edge-to-edge iOS icon while staying centred (SF Symbol fallback stays as is).
        let bleed: CGFloat = icon.image?.isTemplate == true ? 0 : 4
        icon.frame = CGRect(x: inset, y: inset, width: Layout.iconSize, height: Layout.iconSize).insetBy(dx: -bleed, dy: -bleed)
        let textLeading = inset + Layout.iconSize + Layout.iconToText
        let rightEdge = bounds.width - max(inset, 20)
        close.frame = CGRect(x: inset - 5, y: inset - 5, width: Layout.badgeSize, height: Layout.badgeSize)
        now.frame = CGRect(x: textLeading, y: Layout.metaTop(islandBottom: islandBottom), width: 110, height: Layout.metaHeight)
        count.frame = CGRect(x: rightEdge - 34, y: Layout.metaTop(islandBottom: islandBottom), width: 34, height: Layout.metaHeight)
        line.frame = CGRect(x: textLeading, y: Layout.lineTop(islandBottom: islandBottom),
                            width: rightEdge - textLeading, height: Layout.lineHeight)
        if !singleLine {
            // Expanded shape: icon and close button are centred on the whole card with mirrored
            // 20 pt insets, framing the text block like an iOS banner.
            let edge: CGFloat = 20
            icon.frame = CGRect(x: edge, y: (bounds.height - Layout.iconSize) / 2,
                                width: Layout.iconSize, height: Layout.iconSize).insetBy(dx: -bleed, dy: -bleed)
            let leading = edge + Layout.iconSize + 14
            let iconY = (bounds.height - Layout.iconSize) / 2
            close.frame = CGRect(x: edge - 5, y: iconY - 5, width: Layout.badgeSize, height: Layout.badgeSize)
            let closeX = bounds.width - edge + 10
            now.frame.origin.x = leading
            line.frame = CGRect(x: leading, y: line.frame.minY, width: closeX - 10 - leading, height: line.frame.height)
            count.frame.origin.x = closeX - 40
            let bodyTop = Layout.lineTop(islandBottom: islandBottom) + Layout.lineHeight + Layout.bodyGap
            bodyField.frame = CGRect(x: leading, y: bodyTop, width: closeX - 10 - leading,
                                     height: Layout.bodyHeight(bodyField.stringValue))
            bodyField.preferredMaxLayoutWidth = bodyField.frame.width
            return
        }
        if !singleLine {
            let bodyTop = Layout.lineTop(islandBottom: islandBottom) + Layout.lineHeight + Layout.bodyGap
            bodyField.frame = CGRect(x: textLeading, y: bodyTop, width: bounds.width - textLeading - 24,
                                     height: Layout.bodyHeight(bodyField.stringValue))
            bodyField.preferredMaxLayoutWidth = bodyField.frame.width
        }
    }

    override func layout() {
        super.layout()
        layoutCard()
    }

    func updateCount(_ waiting: Int) {
        self.waiting = waiting
        count.stringValue = waiting == 0 ? "" : "+\(waiting)"
        count.setAccessibilityLabel(waiting == 0 ? nil : localization.format("card.waiting", defaultValue: "还有 %@ 条通知",
            waiting.formatted(.number.locale(PluginRuntimeLocalization.locale))))
    }

    func refreshLocalization() {
        close.setAccessibilityLabel(localization.string("card.close", defaultValue: "关闭通知"))
        close.toolTip = localization.string("card.close", defaultValue: "关闭通知")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: localization.string("card.open", defaultValue: "打开通知"), handler: { [weak self] in self?.onOpen(); return true }),
            NSAccessibilityCustomAction(name: localization.string("card.close", defaultValue: "关闭通知"), handler: { [weak self] in self?.onClose(); return true }),
        ])
        updateCount(waiting)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovered = true; close.animator().alphaValue = 1; onHoverChange() }
    override func mouseExited(with event: NSEvent) { isHovered = false; close.animator().alphaValue = 0; onHoverChange() }
    override func mouseUp(with event: NSEvent) { onOpen() }

    private var swipeTotal: CGFloat = 0
    private var swipeConsumed = false
    /// Two-finger swipe up (or a wheel flick up) sends the card back into the island.
    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) { swipeTotal = 0; swipeConsumed = false }
        guard !swipeConsumed, event.momentumPhase.isEmpty else { return }
        // Finger direction independent of the natural-scrolling setting; positive = fingers moving up.
        let up = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        swipeTotal += event.hasPreciseScrollingDeltas ? up : up * 10
        if swipeTotal > 24 { swipeConsumed = true; onClose() }
        if event.phase == .ended || event.phase == .cancelled { swipeTotal = 0 }
    }
    override func accessibilityPerformPress() -> Bool { onOpen(); return true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose() }
        else if event.keyCode == 36 || event.keyCode == 49 { onOpen() }
        else { super.keyDown(with: event) }
    }
    override var acceptsFirstResponder: Bool { true }
    @objc private func dismissCard() { onClose() }
}
