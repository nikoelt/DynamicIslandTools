import AppKit
import QuartzCore
import MacToolsPluginKit

@MainActor
final class IslandNotificationPresenter {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private(set) var window: NSPanel?
    private var surface: NotchMorphView?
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

    func present(_ notification: IslandNotification, anchor: CGRect, waiting: Int,
                 onOpen: @escaping () -> Void, onClose: @escaping () -> Void) {
        hide()
        let housing = NotchMorphMetrics(anchor: anchor, contentSize: .zero, contentTopInset: 0)
        let metrics = NotchMorphMetrics(anchor: anchor, contentSize: CGSize(width: 380, height: 126),
                                       contentTopInset: housing.housingOffset + housing.housingSize.height + 6)
        self.metrics = metrics
        let card = IslandNotificationCard(notification: notification, localization: localization,
                                          onOpen: onOpen, onClose: onClose, onHoverChange: { [weak self] in self?.onHoverChange?() })
        card.updateCount(waiting)
        self.card = card
        let surface = NotchMorphView(content: card)
        self.surface = surface
        let panel = Panel(contentRect: metrics.windowFrame, styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.contentView = surface
        panel.initialFirstResponder = card
        panel.makeFirstResponder(card)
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
        window = nil; surface = nil; card = nil; completion = nil
    }

    isolated deinit { hide() }

    private func expand(_ expanded: Bool) {
        model.target = expanded ? 1 : 0
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            model.snapToTarget(); render(); finish()
        } else if link == nil, let surface {
            let link = surface.displayLink(target: target, selector: #selector(NotchDisplayLinkTarget.step(_:)))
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
        if let metrics { surface?.apply(model: model, metrics: metrics) }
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
    private let onOpen: () -> Void
    private let onClose: () -> Void
    private let onHoverChange: () -> Void
    private let localization: PluginLocalization
    private let close = NSButton()
    private let count = NSTextField(labelWithString: "")
    private(set) var isHovered = false
    private var tracking: NSTrackingArea?
    private var waiting = 0

    init(notification: IslandNotification, localization: PluginLocalization,
         onOpen: @escaping () -> Void, onClose: @escaping () -> Void, onHoverChange: @escaping () -> Void) {
        self.onHoverChange = onHoverChange
        self.onOpen = onOpen; self.onClose = onClose; self.localization = localization
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel([notification.title, notification.body].joined(separator: ". "))
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: localization.string("card.open", defaultValue: "打开通知"), handler: { onOpen(); return true }),
            NSAccessibilityCustomAction(name: localization.string("card.close", defaultValue: "关闭通知"), handler: { onClose(); return true }),
        ])
        let text = NSStackView()
        text.orientation = .vertical; text.alignment = .leading; text.spacing = 4
        if let name = notification.appName {
            let app = NSTextField(labelWithString: name)
            app.font = PluginTypography.caption.nsFont; app.textColor = .secondaryLabelColor
            text.addArrangedSubview(app)
        }
        let title = NSTextField(labelWithString: notification.title)
        title.font = PluginTypography.sectionTitle.nsFont
        title.maximumNumberOfLines = 1; title.lineBreakMode = .byTruncatingTail
        let body = NSTextField(wrappingLabelWithString: notification.body)
        body.font = PluginTypography.body.nsFont
        body.maximumNumberOfLines = 3; body.lineBreakMode = .byWordWrapping
        text.addArrangedSubview(title); text.addArrangedSubview(body)
        let icon = NSImageView()
        icon.image = notification.appIcon
        icon.imageScaling = .scaleProportionallyUpOrDown
        close.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: localization.string("card.close", defaultValue: "关闭通知"))
        close.isBordered = false; close.target = self; close.action = #selector(dismissCard)
        close.alphaValue = 0
        close.setAccessibilityLabel(localization.string("card.close", defaultValue: "关闭通知"))
        count.font = PluginTypography.caption.nsFont; count.textColor = .secondaryLabelColor
        for view in [text, icon, close, count] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            icon.widthAnchor.constraint(equalToConstant: notification.appIcon == nil ? 0 : 32),
            icon.heightAnchor.constraint(equalToConstant: 32),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: notification.appIcon == nil ? 0 : 10),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -34),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            text.bottomAnchor.constraint(lessThanOrEqualTo: count.topAnchor, constant: -4),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            close.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            close.widthAnchor.constraint(equalToConstant: 20), close.heightAnchor.constraint(equalToConstant: 20),
            count.leadingAnchor.constraint(equalTo: text.leadingAnchor),
            count.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateCount(_ waiting: Int) {
        self.waiting = waiting
        count.stringValue = waiting == 0 ? "" : localization.format("card.waiting", defaultValue: "还有 %@ 条通知", waiting.formatted(.number.locale(PluginRuntimeLocalization.locale)))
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

    override func mouseEntered(with event: NSEvent) { isHovered = true; close.alphaValue = 1; onHoverChange() }
    override func mouseExited(with event: NSEvent) { isHovered = false; close.alphaValue = 0; onHoverChange() }
    override func mouseUp(with event: NSEvent) { onOpen() }
    override func accessibilityPerformPress() -> Bool { onOpen(); return true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose() }
        else if event.keyCode == 36 || event.keyCode == 49 { onOpen() }
        else { super.keyDown(with: event) }
    }
    override var acceptsFirstResponder: Bool { true }
    @objc private func dismissCard() { onClose() }
}
