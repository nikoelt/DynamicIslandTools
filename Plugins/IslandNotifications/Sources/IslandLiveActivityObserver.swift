import AppKit
import ApplicationServices

private final class IslandActivitySession: @unchecked Sendable {
    let pid: pid_t
    let application: AXUIElement
    let observer: AXObserver?
    var observed: [AXUIElement] = []
    init(pid: pid_t, application: AXUIElement, observer: AXObserver?) {
        self.pid = pid; self.application = application; self.observer = observer
    }
}

/// Notifications are best effort: some macOS versions do not publish layout
/// changes. Every incoming banner and queued presentation also reads on demand.
@MainActor
final class IslandLiveActivityObserver {
    var onChange: (() -> Void)?
    private var session: IslandActivitySession?
    private var generation = 0
    private var reading: Task<IslandLiveActivityPlacement, Never>?
    private var change: DispatchWorkItem?

    static func isMenuBarAgent(_ app: NSRunningApplication) -> Bool {
        app.bundleURL?.lastPathComponent == "MenuBarAgent.app" || app.executableURL?.lastPathComponent == "MenuBarAgent"
    }

    func refresh(anchor: CGRect) async -> IslandLiveActivityPlacement {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }),
              let desktopTop = NSScreen.screens.first?.frame.maxY,
              let app = NSWorkspace.shared.runningApplications.first(where: Self.isMenuBarAgent) else { return .native }
        let screenFrame = screen.frame
        let pid = app.processIdentifier
        if let reading { return await reading.value }
        if session?.pid != pid { stop() }
        let revision = generation
        let task = Task { await read(pid: pid, screen: screenFrame, desktopTop: desktopTop, anchor: anchor) }
        reading = task
        let result = await task.value
        if generation == revision { reading = nil }
        return result
    }

    private func read(pid: pid_t, screen: CGRect, desktopTop: CGFloat, anchor: CGRect) async -> IslandLiveActivityPlacement {
        let currentGeneration = generation
        let context = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
        let existing = session
        let result = await IslandAX.run { () -> (IslandActivitySession, [CGRect?], Bool) in
            let active: IslandActivitySession
            if let existing { active = existing }
            else {
                let application = AXUIElementCreateApplication(pid)
                _ = IslandAX.setMessagingTimeout(application)
                var observer: AXObserver?
                _ = AXObserverCreate(pid, islandActivityCallback, &observer)
                active = IslandActivitySession(pid: pid, application: application, observer: observer)
            }
            // Replace element subscriptions rather than retaining stale AX handles.
            if let observer = active.observer {
                for element in active.observed {
                    for name in Self.notifications {
                        AXObserverRemoveNotification(observer, element, name as CFString)
                    }
                }
            }
            active.observed = [active.application]
            var frames: [CGRect?] = []
            var complete = true
            var budget = 250
            @IslandAXExecutor func walk(_ element: AXUIElement, depth: Int) {
                guard complete else { return }
                guard budget > 0, depth < 16 else { complete = false; return }
                budget -= 1
                guard let subrole = IslandAX.value(element, kAXSubroleAttribute) as? String else {
                    // Subroles are optional on structural nodes.
                    if IslandAX.value(element, kAXRoleAttribute) == nil { complete = false; return }
                    visitChildren(element, depth: depth)
                    return
                }
                if subrole == "AXLiveActivity" {
                    if (IslandAX.value(element, "AXHidden") as? Bool) == true { return }
                    active.observed.append(element)
                    guard let point = IslandAX.position(element),
                          let raw = IslandAX.value(element, kAXSizeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else {
                        frames.append(nil); return
                    }
                    let value = unsafeDowncast(raw, to: AXValue.self)
                    var size = CGSize.zero
                    guard AXValueGetType(value) == .cgSize, AXValueGetValue(value, .cgSize, &size) else {
                        frames.append(nil); return
                    }
                    frames.append(CGRect(origin: point, size: size))
                    return
                }
                visitChildren(element, depth: depth)
            }
            @IslandAXExecutor func visitChildren(_ element: AXUIElement, depth: Int) {
                guard let children = IslandAX.children(element) else { complete = false; return }
                for child in children { walk(child, depth: depth + 1) }
            }
            if let windows = IslandAX.value(active.application, kAXWindowsAttribute) as? [AXUIElement] {
                for window in windows {
                    active.observed.append(window)
                    walk(window, depth: 0)
                }
            } else { complete = false }
            if let observer = active.observer {
                for element in active.observed {
                    for name in Self.notifications {
                        _ = AXObserverAddNotification(observer, element, name as CFString,
                                                      UnsafeMutableRawPointer(bitPattern: context))
                    }
                }
            }
            return (active, frames, complete)
        }
        // The initial stop for a changed process is intentional; a subsequent stop
        // invalidates this result and prevents an unloaded observer reattaching.
        guard generation == currentGeneration else {
            await Self.remove(result.0)
            return .native
        }
        if session == nil {
            session = result.0
            if let observer = result.0.observer {
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
        }
        return .resolve(axFrames: result.1, complete: result.2, desktopTop: desktopTop, screen: screen, anchor: anchor)
    }

    nonisolated private static let notifications = [kAXCreatedNotification, kAXUIElementDestroyedNotification,
                                                   kAXLayoutChangedNotification, kAXMovedNotification, kAXResizedNotification]

    fileprivate func changed() {
        guard change == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.change = nil
            self.onChange?()
        }
        change = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(20), execute: work)
    }

    private static func remove(_ session: IslandActivitySession) async {
        await IslandAX.run {
            guard let observer = session.observer else { return }
            for element in session.observed {
                for name in notifications { AXObserverRemoveNotification(observer, element, name as CFString) }
            }
        }
    }

    func stop() {
        generation += 1
        reading?.cancel(); reading = nil
        change?.cancel(); change = nil
        if let session {
            if let observer = session.observer {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
            Task { await Self.remove(session) }
        }
        session = nil
    }

    isolated deinit { stop() }
}

private func islandActivityCallback(_ observer: AXObserver, _ element: AXUIElement,
                                    _ notification: CFString, _ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let address = UInt(bitPattern: context)
    MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
        Unmanaged<IslandLiveActivityObserver>.fromOpaque(pointer).takeUnretainedValue().changed()
    }
}
