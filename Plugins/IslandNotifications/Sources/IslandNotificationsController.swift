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
    private let activities = IslandLiveActivityObserver()
    private var placement = IslandLiveActivityPlacement.camera
    private var preparing = false
    private var fallingBack = false
    private let presenter: IslandNotificationPresenter
    private let logger = Logger(subsystem: "MacTools.IslandNotifications", category: "lifecycle")
    private var queue = IslandNotificationQueue<IslandNotification>()
    private var hidden: [IslandNotification] = []
    private var ignored: [IslandAXElement] = []
    private var receiving: [IslandAXElement] = []
    private var pending: [IslandAXElement] = []
    private var generation = 0
    private var ready = false
    private var lifetime: IslandNotificationLifetime?
    private var closing = false
    private var anchor: CGRect?
    private var trustTimer: Timer?
    private var hoverTimer: Timer?
    private var lifetimeTimer: Timer?
    private var blocked = false
    private var localeSubscription: AnyCancellable?
    private var appObservers: [NSObjectProtocol] = []
    private var workspaceObserver: NSObjectProtocol?

    init(storage: any PluginStorage, localization: PluginLocalization) {
        self.storage = storage
        enabled = storage.bool(forKey: "enabled")
        presenter = IslandNotificationPresenter(localization: localization)
        activities.onChange = { [weak self] in self?.activityChanged() }
        observer.onWindow = { [weak self] in self?.receive($0) }
        observer.onRemoved = { [weak self] element in
            self?.hidden.removeAll { CFEqual($0.element, element.value) }
            self?.ignored.removeAll { CFEqual($0.value, element.value) }
        }
        presenter.onHoverChange = { [weak self] in self?.updateLifetime() }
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
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleURL?.path == "/System/Library/CoreServices/NotificationCenter.app" || IslandLiveActivityObserver.isMenuBarAgent(app) else { return }
            MainActor.assumeIsolated { self?.refresh(); self?.activityChanged() }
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
            stop(); onStateChange?(); return
        }
        updateTimer()
        guard trusted, anchor != nil else { stop(); onStateChange?(); return }
        if observer.pid == nil {
            observer.start(onAttached: { [weak self] in self?.recoverStrandedWindows() }, onExit: { [weak self] in
                guard let self else { return }
                self.stop()
                self.refresh()
            })
        }
        onStateChange?()
    }

    private func recoverStrandedWindows() {
        guard let anchor, let normalPosition = Self.normalPosition(for: anchor) else { return }
        let desktopMinX = Self.desktopMinX
        let generation = generation
        let logger = logger
        Task {
            let windows = await observer.windows()
            let existing = await IslandAX.run {
                var existing: [IslandAXElement] = []
                for window in windows {
                    let snapshot = IslandAXWindowSnapshot(window: window.value)
                    if IslandMovePolicy.allowsRecovery(position: IslandAX.position(window.value), desktopMinX: desktopMinX,
                                                       notificationCount: snapshot.groups.count,
                                                       hasUnexpectedContent: snapshot.unexpected, complete: snapshot.complete) {
                        if IslandAX.move(window.value, to: normalPosition) { logger.info("Recovered a stranded notification window") }
                        else { logger.error("Could not recover a stranded notification window") }
                    }
                    existing += snapshot.groups.map { IslandAXElement(value: $0.element) }
                }
                return existing
            }
            guard self.generation == generation else { return }
            ignored = existing
            ready = true
        }
    }

    private func updateTimer() {
        let waitingForTrust = active && enabled && !trusted
        if !waitingForTrust { trustTimer?.invalidate(); trustTimer = nil }
        else if trustTimer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            trustTimer = timer
        }
        let hasCards = queue.current != nil || !queue.waiting.isEmpty
        guard active, enabled, trusted, anchor != nil, hasCards else {
            hoverTimer?.invalidate(); hoverTimer = nil
            return
        }
        guard hoverTimer == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func updateLifetime() {
        lifetimeTimer?.invalidate(); lifetimeTimer = nil
        guard !closing, queue.current != nil else { return }
        let paused = blocked || presenter.isHovered
        if lifetime?.advance(to: ProcessInfo.processInfo.systemUptime, paused: paused) == true {
            finishCurrent(dismissNative: false)
            return
        }
        guard !paused, let remaining = lifetime?.remaining else { return }
        let timer = Timer(timeInterval: remaining, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLifetime() }
        }
        RunLoop.main.add(timer, forMode: .common)
        lifetimeTimer = timer
    }

    func deactivate() {
        active = false
        for token in appObservers { NotificationCenter.default.removeObserver(token) }
        appObservers.removeAll()
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        workspaceObserver = nil
        stop()
    }

    isolated deinit { deactivate() }

    private func stop() {
        generation += 1; ready = false; receiving.removeAll(); pending.removeAll()
        observer.stop()
        activities.stop()
        preparing = false; fallingBack = false; placement = .camera
        presenter.hide()
        IslandAX.restorePersistentWindows(hidden, desktopMinX: Self.desktopMinX)
        self.hidden.removeAll(); ignored.removeAll(); queue.removeAll()
        lifetimeTimer?.invalidate(); lifetimeTimer = nil
        lifetime = nil; closing = false; blocked = false
        updateTimer()
    }

    private func receive(_ window: IslandAXElement) {
        guard active, ready, !fallingBack else { return }
        if receiving.contains(where: { CFEqual($0.value, window.value) }) {
            if !pending.contains(where: { CFEqual($0.value, window.value) }) { pending.append(window) }
            return
        }
        receiving.append(window)
        let generation = generation
        Task {
            defer {
                if self.generation == generation {
                    receiving.removeAll { CFEqual($0.value, window.value) }
                    if pending.contains(where: { CFEqual($0.value, window.value) }) {
                        pending.removeAll { CFEqual($0.value, window.value) }
                        receive(window)
                    }
                }
            }
            let snapshot = await IslandAX.run { IslandAXWindowSnapshot(window: window.value) }
            // Check live hardware/permission immediately before submitting the mutation.
            guard self.generation == generation, active else { return }
            let currentTrust = AXIsProcessTrusted()
            let nextAnchor = Self.notchAnchor()
            if currentTrust != trusted || nextAnchor != anchor { refresh(); return }
            await pruneStaleElements()
            guard self.generation == generation else { return }
            if snapshot.complete, !snapshot.unexpected {
                hidden.removeAll { item in
                    item.style == .temporary && CFEqual(item.window, window.value) &&
                        !snapshot.groups.contains { CFEqual($0.element, item.element) }
                }
            }
            guard let nextAnchor, let normalPosition = Self.normalPosition(for: nextAnchor),
                  IslandMovePolicy.allowsMove(enabled: enabled, trusted: currentTrust, hasNotch: true,
                                             notificationCount: snapshot.groups.count,
                                             hasUnexpectedContent: snapshot.unexpected, complete: snapshot.complete),
                  !snapshot.groups.contains(where: { group in ignored.contains { CFEqual($0.value, group.element) } }) else { return }
            let fresh = snapshot.groups.filter { group in !hidden.contains { CFEqual($0.element, group.element) } }
            guard !fresh.isEmpty else { return }
            // Read before any mutation: a failed or expanded system activity keeps
            // the native banner visible. Never rely on an idle geometry cache.
            let nextPlacement = await activities.refresh(anchor: nextAnchor)
            guard self.generation == generation, !fallingBack else { return }
            guard nextPlacement != .native else {
                await fallBackToNative(additionalWindow: window, position: normalPosition)
                return
            }
            if placement != nextPlacement {
                placement = nextPlacement
                if let current = queue.current, !closing, !blocked { show(current, anchor: nextAnchor) }
            }
            let prior = hidden.first(where: { CFEqual($0.window, window.value) })?.originalPosition
            let offscreen = Self.offscreenPosition
            let desktopMinX = Self.desktopMinX
            let original = await IslandAX.run { () -> CGPoint? in
                guard AXIsProcessTrusted(), let position = IslandAX.position(window.value),
                      IslandAX.isPositionSettable(window.value), IslandAX.move(window.value, to: offscreen) else { return nil }
                return IslandMovePolicy.originalPosition(position: position, prior: prior,
                                                         desktopMinX: desktopMinX, normalPosition: normalPosition)
            }
            guard let original else { return }
            guard self.generation == generation, !fallingBack else {
                // Disable/display changes or native fallback can race an in-flight move. Roll it back.
                _ = await IslandAX.move(window.value, to: original)
                return
            }
            for group in fresh {
                let notification = IslandNotification(element: group.element, window: window.value, originalPosition: original,
                                                      style: group.style, title: group.title, body: group.body, identityHints: group.hints)
                hidden.append(notification)
                notification.resolveIdentity()
                queue.append(notification)
            }
            await observer.observeRemoval(of: fresh.map { IslandAXElement(value: $0.element) })
            guard self.generation == generation else { return }
            presenter.updateCount(queue.waiting.count)
            presentNext()
        }
    }

    private func pruneStaleElements() async {
        let hidden = hidden
        let ignored = ignored
        let generation = generation
        let (invalid, invalidIgnored) = await IslandAX.run {
            (hidden.filter { IslandAX.isInvalid($0.element) }, ignored.filter { IslandAX.isInvalid($0.value) })
        }
        guard self.generation == generation else { return }
        self.hidden.removeAll { item in invalid.contains { $0 === item } }
        self.ignored.removeAll { item in invalidIgnored.contains { CFEqual($0.value, item.value) } }
    }

    private func presentNext(checkBlocking: Bool = true) {
        guard let anchor, !closing, !preparing, !fallingBack, queue.current == nil else { updateTimer(); return }
        if checkBlocking { blocked = hoverPanelVisible(over: anchor) }
        guard !blocked, !queue.waiting.isEmpty else { updateTimer(); return }
        preparing = true
        let generation = generation
        Task {
            let nextPlacement = await activities.refresh(anchor: anchor)
            guard self.generation == generation, !fallingBack else { return }
            preparing = false
            guard nextPlacement != .native else { await fallBackToNative(); return }
            placement = nextPlacement
            blocked = hoverPanelVisible(over: anchor)
            guard let notification = queue.presentNext(blocked: blocked) else { updateTimer(); return }
            lifetime = IslandNotificationLifetime(style: notification.style, now: ProcessInfo.processInfo.systemUptime)
            show(notification, anchor: anchor)
            presenter.announce(notification)
            updateLifetime()
            updateTimer()
        }
    }

    private func show(_ notification: IslandNotification, anchor: CGRect) {
        let activity: CGRect?
        if case .split(let frame) = placement { activity = frame } else { activity = nil }
        presenter.present(notification, anchor: anchor, activity: activity, waiting: queue.waiting.count,
                          onOpen: { [weak self] in self?.openCurrent() },
                          onClose: { [weak self] in self?.finishCurrent(dismissNative: true) })
    }

    private func activityChanged() {
        // No AX traversal or polling while idle. The next banner always refreshes.
        guard active, !fallingBack, !closing, let anchor, queue.current != nil else { return }
        let generation = generation
        Task {
            let next = await activities.refresh(anchor: anchor)
            guard self.generation == generation, !fallingBack, !closing else { return }
            guard next != .native else { await fallBackToNative(); return }
            guard next != placement || presenter.window == nil else { return }
            placement = next
            if let current = queue.current, !blocked { show(current, anchor: anchor) }
        }
    }

    private func fallBackToNative(additionalWindow: IslandAXElement? = nil, position: CGPoint? = nil) async {
        guard !fallingBack else { return }
        fallingBack = true
        presenter.hide()
        lifetimeTimer?.invalidate(); lifetimeTimer = nil
        let notifications = hidden
        let generation = generation
        let logger = logger
        let desktopMinX = Self.desktopMinX
        await IslandAX.run {
            var restored: [AXUIElement] = []
            for item in notifications where !restored.contains(where: { CFEqual($0, item.window) }) {
                if !IslandAX.isInvalid(item.window), !IslandAX.move(item.window, to: item.originalPosition) {
                    logger.error("Could not restore a notification after a Live Activity changed")
                }
                restored.append(item.window)
            }
            // A reused NotificationCenter window may still be off screen even
            // after its previous temporary banner has expired and been pruned.
            if let additionalWindow, let position,
               !restored.contains(where: { CFEqual($0, additionalWindow.value) }),
               let current = IslandAX.position(additionalWindow.value), current.x < desktopMinX - 5000,
               !IslandAX.move(additionalWindow.value, to: position) {
                logger.error("Could not restore a reused native notification window")
            }
        }
        guard self.generation == generation else { return }
        // Reattach using normal recovery, which marks the existing native banners
        // as ignored. They must not be captured again by a delayed AX callback.
        stop()
        refresh()
    }

    private func openCurrent() {
        guard !closing, let notification = queue.current else { return }
        closing = true
        lifetimeTimer?.invalidate(); lifetimeTimer = nil
        let generation = generation
        Task {
            let opened = await IslandAX.perform("Show", on: notification.element)
            guard self.generation == generation else { return }
            if !opened, let url = notification.appURL {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
            }
            closing = false
            finishCurrent(dismissNative: !opened)
        }
    }

    private func finishCurrent(dismissNative: Bool) {
        guard !closing, let notification = queue.current else { return }
        closing = true
        lifetimeTimer?.invalidate(); lifetimeTimer = nil
        let generation = generation
        let desktopMinX = Self.desktopMinX
        Task {
            if dismissNative, notification.style == .persistent {
                await IslandAX.run {
                    if let position = IslandAX.position(notification.window), position.x < desktopMinX - 5000,
                       !IslandAX.perform("Close", on: notification.element) {
                        _ = IslandAX.move(notification.window, to: notification.originalPosition)
                    }
                }
            }
            guard self.generation == generation else { return }
            presenter.dismiss { [weak controller = self] in
                guard let self = controller, self.generation == generation else { return }
                if notification.style == .temporary { self.hidden.removeAll { $0 === notification } }
                self.queue.finish(); self.lifetime = nil; self.closing = false
                self.presentNext()
            }
        }
    }

    private func tick() {
        guard active else { return }
        guard enabled, trusted, let anchor else { return }
        let wasBlocked = blocked
        blocked = hoverPanelVisible(over: anchor)
        if !closing, queue.current != nil {
            if blocked { presenter.hide() }
            else if presenter.window == nil { activityChanged() }
            if blocked != wasBlocked { updateLifetime() }
        } else { presentNext(checkBlocking: false) }
    }

    private static var desktopMinX: CGFloat { NSScreen.screens.map(\.frame.minX).min() ?? 0 }
    private static var offscreenPosition: CGPoint { CGPoint(x: desktopMinX - 100_000, y: -100_000) }

    private static func normalPosition(for anchor: CGRect) -> CGPoint? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }),
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        return CGDisplayBounds(id.uint32Value).origin
    }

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
