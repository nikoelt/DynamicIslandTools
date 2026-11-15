import AppKit
import Combine
import ApplicationServices
import MacToolsPluginKit
import OSLog

@MainActor
final class IslandNotificationsController {
    var onStateChange: (() -> Void)?
    private(set) var enabled: Bool
    private(set) var trusted = AXIsProcessTrusted()
    private(set) var hasDisplay = false
    private var active = false
    private let storage: any PluginStorage
    private let observer = IslandNotificationObserver()
    private let presenter: IslandNotificationPresenter
    private let logger = Logger(subsystem: "MacTools.IslandNotifications", category: "lifecycle")
    private var queue = IslandNotificationQueue<IslandNotification>()
    private var hidden: [IslandNotification] = []
    private var ignored: [AXUIElement] = []
    private var lifetime: IslandNotificationLifetime?
    private var closing = false
    private var anchor: CGRect?
    private var timer: Timer?
    private var lastMaintenance: TimeInterval = 0
    private var localeSubscription: AnyCancellable?
    private var appObservers: [NSObjectProtocol] = []

    init(storage: any PluginStorage, localization: PluginLocalization) {
        self.storage = storage
        enabled = storage.bool(forKey: "enabled")
        presenter = IslandNotificationPresenter(localization: localization)
        observer.onWindow = { [weak self] in self?.receive($0) }
        localeSubscription = PluginRuntimeLocalization.source.$revision.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.presenter.refreshLocalization() }
        }
    }

    func activate() {
        guard !active else { return }
        active = true
        for name in [NSApplication.didChangeScreenParametersNotification, NSApplication.didBecomeActiveNotification, NSApplication.willTerminateNotification] {
            appObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let isTermination = note.name == NSApplication.willTerminateNotification
                MainActor.assumeIsolated {
                    if isTermination { self?.deactivate() }
                    else { self?.refresh() }
                }
            })
        }
        refresh()
    }

    func setEnabled(_ value: Bool) {
        enabled = value; storage.set(value, forKey: "enabled")
        refresh(); onStateChange?()
    }

    func refresh() {
        trusted = AXIsProcessTrusted()
        let nextAnchor = Self.notchAnchor()
        hasDisplay = nextAnchor != nil
        if nextAnchor != anchor { stop(); anchor = nextAnchor }
        guard active, enabled else {
            stop(); timer?.invalidate(); timer = nil; onStateChange?(); return
        }
        updateTimer()
        guard trusted, anchor != nil else { stop(); onStateChange?(); return }
        if observer.pid == nil, observer.start() {
            recoverStrandedWindows()
            // Leave pre-existing native notifications alone when enabling/restarting.
            ignored = observer.windows.flatMap { IslandAXWindowSnapshot(window: $0).groups.map(\.element) }
        }
        onStateChange?()
    }

    private func recoverStrandedWindows() {
        // AX uses top-left display coordinates, unlike AppKit's bottom-left frames.
        guard let anchor, let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }),
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
        let normalPosition = CGDisplayBounds(id.uint32Value).origin
        for window in observer.windows {
            let snapshot = IslandAXWindowSnapshot(window: window)
            guard IslandMovePolicy.allowsRecovery(position: IslandAX.position(window), desktopMinX: Self.desktopMinX,
                                                  notificationCount: snapshot.groups.count,
                                                  hasUnexpectedContent: snapshot.unexpected, complete: snapshot.complete) else { continue }
            if IslandAX.move(window, to: normalPosition) {
                logger.info("Recovered a stranded notification window")
            } else {
                logger.error("Could not recover a stranded notification window")
            }
        }
    }

    private func updateTimer() {
        guard active, enabled else { timer?.invalidate(); timer = nil; return }
        let interval: TimeInterval = queue.current != nil || !queue.waiting.isEmpty ? 0.1 : 1
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func deactivate() {
        active = false
        timer?.invalidate(); timer = nil
        for token in appObservers { NotificationCenter.default.removeObserver(token) }
        appObservers.removeAll()
        stop()
    }

    isolated deinit { deactivate() }

    private func stop() {
        observer.stop()
        presenter.hide()
        // A window can contain several alerts. Restore each live window once.
        var restored: [AXUIElement] = []
        for notification in hidden where notification.style == .persistent {
            guard !restored.contains(where: { CFEqual($0, notification.window) }),
                  !IslandAX.isInvalid(notification.element) else { continue }
            // A transient AX read failure must not discard our restoration obligation.
            if let position = IslandAX.position(notification.window), position.x >= Self.desktopMinX - 5000 { continue }
            if !IslandAX.move(notification.window, to: notification.originalPosition) {
                logger.error("Could not restore a hidden persistent notification window")
            }
            restored.append(notification.window)
        }
        hidden.removeAll(); ignored.removeAll(); queue.removeAll()
        lifetime = nil; closing = false
        updateTimer()
    }

    private func receive(_ window: AXUIElement) {
        // Recheck live hardware/permission at the mutation boundary, including a lid closure.
        guard active, let anchor = Self.notchAnchor(), anchor == self.anchor else { return }
        let snapshot = IslandAXWindowSnapshot(window: window)
        guard IslandMovePolicy.allowsMove(enabled: enabled, trusted: AXIsProcessTrusted(), hasNotch: true,
                                         notificationCount: snapshot.groups.count,
                                         hasUnexpectedContent: snapshot.unexpected, complete: snapshot.complete),
              !snapshot.groups.contains(where: { group in ignored.contains { CFEqual($0, group.element) } }) else { return }
        let fresh = snapshot.groups.filter { group in !hidden.contains { CFEqual($0.element, group.element) } }
        guard !fresh.isEmpty, let position = IslandAX.position(window) else { return }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &settable) == .success,
              settable.boolValue else { return }
        let original = hidden.first(where: { CFEqual($0.window, window) })?.originalPosition ?? position
        guard IslandAX.move(window, to: Self.offscreenPosition) else { return }
        for group in fresh {
            let notification = IslandNotification(element: group.element, window: window, originalPosition: original,
                                                  style: group.style, title: group.title, body: group.body, identityHints: group.hints)
            hidden.append(notification)
            notification.resolveIdentity()
            queue.append(notification)
        }
        presenter.updateCount(queue.waiting.count)
        presentNext()
    }

    private func presentNext() {
        updateTimer()
        guard let anchor, !closing,
              let notification = queue.presentNext(blocked: hoverPanelVisible(over: anchor)) else { return }
        lifetime = IslandNotificationLifetime(style: notification.style, now: ProcessInfo.processInfo.systemUptime)
        show(notification, anchor: anchor)
        presenter.announce(notification)
    }

    private func show(_ notification: IslandNotification, anchor: CGRect) {
        presenter.present(notification, anchor: anchor, waiting: queue.waiting.count,
                          onOpen: { [weak self] in self?.openCurrent() },
                          onClose: { [weak self] in self?.finishCurrent(dismissNative: true) })
    }

    private func openCurrent() {
        guard !closing, let notification = queue.current else { return }
        let opened = IslandAX.perform("Show", on: notification.element)
        if !opened, let url = notification.appURL {
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        // Show may be asynchronous; retain persistent records for teardown restoration.
        finishCurrent(dismissNative: false)
    }

    private func finishCurrent(dismissNative: Bool) {
        guard !closing, let notification = queue.current else { return }
        if dismissNative, notification.style == .persistent, isStillHidden(notification) {
            // Retain its identity until AX removes it to avoid duplicate creation callbacks.
            if !IslandAX.perform("Close", on: notification.element) {
                // If the native action fails, put the alert back rather than strand it.
                _ = IslandAX.move(notification.window, to: notification.originalPosition)
            }
        }
        closing = true
        presenter.dismiss { [weak self] in
            guard let self else { return }
            queue.finish(); lifetime = nil; closing = false
            presentNext()
        }
    }

    private func tick() {
        guard active else { return }
        let currentTrust = AXIsProcessTrusted()
        let nextAnchor = Self.notchAnchor()
        if currentTrust != trusted || nextAnchor != anchor { refresh(); return }
        guard enabled, trusted, let anchor else { return }
        if let pid = observer.pid, NSRunningApplication(processIdentifier: pid)?.isTerminated != false {
            stop(); refresh(); return
        }
        if observer.pid == nil { refresh(); return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastMaintenance >= 1 {
            // Prune expired AX elements without discarding queued title/body snapshots.
            hidden.removeAll { IslandAX.isInvalid($0.element) }
            ignored.removeAll { IslandAX.isInvalid($0) }
            lastMaintenance = now
        }
        let blocked = hoverPanelVisible(over: anchor)
        let hovered = presenter.isHovered
        if !closing, let notification = queue.current {
            if blocked { presenter.hide() }
            else if presenter.window == nil { show(notification, anchor: anchor) }
            if lifetime?.advance(to: ProcessInfo.processInfo.systemUptime, paused: hovered || blocked) == true {
                finishCurrent(dismissNative: false)
            }
        } else { presentNext() }
    }

    private func isStillHidden(_ notification: IslandNotification) -> Bool {
        guard let position = IslandAX.position(notification.window) else { return false }
        return position.x < Self.desktopMinX - 5000
    }

    private static var desktopMinX: CGFloat { NSScreen.screens.map(\.frame.minX).min() ?? 0 }
    private static var offscreenPosition: CGPoint { CGPoint(x: desktopMinX - 100_000, y: -100_000) }

    private static func notchAnchor() -> CGRect? {
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  CGDisplayIsBuiltin(id.uint32Value) != 0, CGDisplayIsActive(id.uint32Value) != 0,
                  let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
                  !left.isEmpty, !right.isEmpty else { continue }
            let height = max(left.height, right.height)
            let width = screen.frame.width - left.width - right.width
            guard height > 0, width > 0 else { continue }
            return CGRect(x: screen.frame.minX + left.width, y: screen.frame.maxY - height, width: width, height: height)
        }
        return nil
    }

    private func hoverPanelVisible(over anchor: CGRect) -> Bool {
        // Host-owned hover panels and this plugin's panel share the process. No
        // public PluginKit layout change or host coordination hook is necessary.
        let area = anchor.insetBy(dx: 0, dy: -64)
        return NSApp.windows.contains { window in
            window !== presenter.window && window.isVisible && window is NSPanel &&
                window.styleMask.contains(.nonactivatingPanel) && window.frame.width >= 260 &&
                window.frame.height > 64 && window.frame.intersects(area)
        }
    }
}
