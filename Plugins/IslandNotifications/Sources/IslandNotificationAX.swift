import AppKit
import ApplicationServices
import OSLog

// Ordinary cross-process AX messaging runs on this serial executor. Lifecycle
// restoration is synchronous so plugin unload and app exit cannot abandon alerts.
@globalActor
actor IslandAXExecutor {
    static let shared = IslandAXExecutor()
}

struct IslandAXElement: @unchecked Sendable {
    let value: AXUIElement
}

@IslandAXExecutor
enum IslandAX {
    static func run<T: Sendable>(_ operation: @IslandAXExecutor @Sendable () -> T) -> T { operation() }

    @discardableResult
    nonisolated static func setMessagingTimeout(_ element: AXUIElement, timeout: Float = 0.05) -> Bool {
        // Elements returned by AX reads and callbacks do not inherit the app timeout.
        return AXUIElementSetMessagingTimeout(element, timeout) == .success
    }

    nonisolated static func value(_ element: AXUIElement, _ attribute: String, timeout: Float = 0.05) -> CFTypeRef? {
        guard setMessagingTimeout(element, timeout: timeout) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String {
        value(element, attribute) as? String ?? ""
    }

    static func children(_ element: AXUIElement, timeout: Float = 0.05) -> [AXUIElement]? {
        guard setMessagingTimeout(element, timeout: timeout) else { return nil }
        var result: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &result)
        if error == .noValue || error == .attributeUnsupported { return [] }
        guard error == .success else { return nil }
        return result as? [AXUIElement]
    }

    static func containingWindow(_ element: AXUIElement) -> AXUIElement? {
        if string(element, kAXRoleAttribute) == kAXWindowRole { return element }
        guard let raw = value(element, kAXWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(raw, to: AXUIElement.self)
    }

    nonisolated static func isInvalid(_ element: AXUIElement) -> Bool {
        guard setMessagingTimeout(element) else { return false }
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &result) == .invalidUIElement
    }

    nonisolated static func position(_ element: AXUIElement, timeout: Float = 0.05) -> CGPoint? {
        guard let raw = value(element, kAXPositionAttribute, timeout: timeout), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        var point = CGPoint.zero
        guard AXValueGetType(value) == .cgPoint, AXValueGetValue(value, .cgPoint, &point),
              point.x.isFinite, point.y.isFinite else { return nil }
        return point
    }

    nonisolated static func move(_ window: AXUIElement, to point: CGPoint) -> Bool {
        guard setMessagingTimeout(window) else { return false }
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
    }

    // The caller must finish restoration before returning from deactivate/quit.
    // Every remote operation below uses the same 0.05-second element timeout.
    nonisolated static func restorePersistentWindows(_ notifications: [IslandNotification], desktopMinX: CGFloat) {
        let logger = Logger(subsystem: "MacTools.IslandNotifications", category: "lifecycle")
        var restored: [AXUIElement] = []
        for notification in notifications where notification.style == .persistent {
            guard !restored.contains(where: { CFEqual($0, notification.window) }),
                  !isInvalid(notification.element) else { continue }
            if let position = position(notification.window), position.x >= desktopMinX - 5000 { continue }
            if !move(notification.window, to: notification.originalPosition) {
                logger.error("Could not restore a hidden persistent notification window")
            }
            restored.append(notification.window)
        }
    }

    static func perform(_ name: String, on element: AXUIElement) -> Bool {
        guard setMessagingTimeout(element) else { return false }
        var raw: CFArray?
        guard AXUIElementCopyActionNames(element, &raw) == .success,
              let actions = raw as? [String],
              let action = actions.first(where: { $0 == name || $0.hasPrefix("Name:\(name)\n") }) else { return false }
        return AXUIElementPerformAction(element, action as CFString) == .success
    }

    static func isPositionSettable(_ window: AXUIElement) -> Bool {
        guard setMessagingTimeout(window) else { return false }
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &settable) == .success && settable.boolValue
    }
}

// AX handles and captured content are immutable; UI metadata stays on MainActor.
final class IslandNotification: @unchecked Sendable {
    let element: AXUIElement
    let window: AXUIElement
    let originalPosition: CGPoint
    let style: IslandNotificationStyle
    let title: String
    let body: String
    let identityHints: [String]
    @MainActor var appURL: URL?
    @MainActor var appName: String?
    @MainActor var appIcon: NSImage?

    init(element: AXUIElement, window: AXUIElement, originalPosition: CGPoint,
         style: IslandNotificationStyle, title: String, body: String, identityHints: [String]) {
        self.element = element
        self.window = window
        self.originalPosition = originalPosition
        self.style = style
        self.title = title
        self.body = body
        self.identityHints = identityHints
    }

    /// Extracts the sending app from a banner description such as "Messages, Alex, Hi".
    nonisolated static func appName(fromDescription description: String, title: String, body: String) -> String? {
        let trimmed = description.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        for suffix in [", \(title), \(body)", ", \(title)"] where !title.isEmpty && trimmed.hasSuffix(suffix) {
            let app = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if !app.isEmpty { return app }
        }
        let first = trimmed.components(separatedBy: ", ").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return first.isEmpty || first == title ? nil : first
    }

    @MainActor func resolveIdentity() {
        guard identityHints.contains(where: { !$0.isEmpty }) else { return }
        let runningApplications = NSWorkspace.shared.runningApplications
        for hint in identityHints where !hint.isEmpty {
            let running = runningApplications.first {
                $0.bundleIdentifier != "com.apple.notificationcenterui" &&
                    ($0.bundleIdentifier == hint || $0.localizedName == hint)
            }
            let url = running?.bundleURL
                ?? (hint.contains(".") && !hint.contains(" ") ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: hint) : nil)
                ?? Self.installedApplication(named: hint)
            guard let url, url.path != "/System/Library/CoreServices/NotificationCenter.app" else { continue }
            appURL = url
            appName = running?.localizedName ?? FileManager.default.displayName(atPath: url.path)
            appIcon = running?.icon ?? NSWorkspace.shared.icon(forFile: url.path)
            return
        }
        // Keep the name from the description even when no bundle is found.
        if let first = identityHints.first, !first.isEmpty, !first.contains(", ") { appName = first }
    }

    /// Finds a not-running app by display name in the standard application folders.
    private static func installedApplication(named name: String) -> URL? {
        guard !name.isEmpty, !name.contains("/") else { return nil }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                       NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
        for folder in folders {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".app")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }
}

/// A complete structural read is required before moving a full-screen AX window.
struct IslandAXWindowSnapshot: @unchecked Sendable {
    struct Group {
        let element: AXUIElement
        let style: IslandNotificationStyle
        let title: String
        let body: String
        let hints: [String]
    }
    var groups: [Group] = []
    var unexpected = false
    var complete = true

    @IslandAXExecutor init(window: AXUIElement) {
        var budget = 300
        func walk(_ element: AXUIElement, depth: Int) {
            guard complete, !unexpected else { return }
            guard budget > 0, depth < 20 else { complete = false; return }
            budget -= 1
            let role = IslandAX.string(element, kAXRoleAttribute)
            let subrole = IslandAX.string(element, kAXSubroleAttribute)
            if let style = IslandNotificationStyle(subrole: subrole), role == kAXGroupRole {
                guard let children = IslandAX.children(element) else { complete = false; return }
                var text: [String] = []
                var hints = [kAXDescriptionAttribute, kAXTitleAttribute, kAXIdentifierAttribute].map { IslandAX.string(element, $0) }
                for child in children {
                    let role = IslandAX.string(child, kAXRoleAttribute)
                    if role == kAXStaticTextRole {
                        text.append(IslandAX.string(child, kAXValueAttribute))
                    } else if role == kAXImageRole {
                        hints += [kAXDescriptionAttribute, kAXTitleAttribute, kAXIdentifierAttribute].map { IslandAX.string(child, $0) }
                    }
                }
                guard !text.isEmpty, text.contains(where: { !$0.isEmpty }) else { complete = false; return }
                let title = text.first ?? ""
                let body = text.dropFirst().joined(separator: "\n")
                // macOS 27 describes a banner as "<App>, <title>, <body>"; the app comes first.
                if let app = IslandNotification.appName(fromDescription: hints.first ?? "", title: title, body: body) {
                    hints.insert(app, at: 0)
                }
                groups.append(Group(element: element, style: style, title: title, body: body, hints: hints))
                return
            }
            // Structural wrappers are allowed; history, controls and unrelated text aren't.
            // macOS 27 wraps banners in a SwiftUI hosting container (AXGroup/AXHostingView) under the window.
            let structuralSubrole = subrole.isEmpty || subrole == "AXSystemDialog" || (role == kAXGroupRole && subrole == "AXHostingView")
            guard [kAXWindowRole, kAXGroupRole, kAXScrollAreaRole].contains(role), structuralSubrole else {
                unexpected = true; return
            }
            guard let children = IslandAX.children(element) else { complete = false; return }
            for child in children {
                walk(child, depth: depth + 1)
                if unexpected || !complete { return }
            }
        }
        guard IslandAX.string(window, kAXRoleAttribute) == kAXWindowRole,
              IslandAX.string(window, kAXSubroleAttribute) == "AXSystemDialog" else {
            unexpected = true
            return
        }
        walk(window, depth: 0)
    }
}

// The run-loop source is managed on main; registration and removal can message
// the remote process, so they belong to the AX executor too.
private final class IslandAXSession: @unchecked Sendable {
    let observer: AXObserver
    let application: AXUIElement
    init(observer: AXObserver, application: AXUIElement) {
        self.observer = observer; self.application = application
    }
}

@MainActor
final class IslandNotificationObserver {
    var onWindow: ((IslandAXElement) -> Void)?
    var onRemoved: ((IslandAXElement) -> Void)?
    private var session: IslandAXSession?
    private var generation = 0
    private var starting = false
    private var retry: DispatchWorkItem?
    private var processSource: DispatchSourceProcess?
    private(set) var pid: pid_t?
    private var pendingElements: [IslandAXElement] = []
    private var flush: DispatchWorkItem?

    func start(onAttached: @escaping () -> Void, onExit: @escaping () -> Void) {
        guard session == nil, !starting, retry == nil else { return }
        attach(remaining: 10, generation: generation, onAttached: onAttached, onExit: onExit)
    }

    private func attach(remaining: Int, generation: Int,
                        onAttached: @escaping () -> Void, onExit: @escaping () -> Void) {
        guard self.generation == generation, AXIsProcessTrusted() else { return }
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleURL?.path == "/System/Library/CoreServices/NotificationCenter.app"
        }) else {
            scheduleRetry(remaining: remaining, generation: generation, onAttached: onAttached, onExit: onExit)
            return
        }
        starting = true
        let pid = app.processIdentifier
        // Keep self alive until registration either attaches or removes its context.
        let context = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
        Task {
            let next = await IslandAX.run { () -> IslandAXSession? in
                let application = AXUIElementCreateApplication(pid)
                guard IslandAX.setMessagingTimeout(application) else { return nil }
                var observer: AXObserver?
                let status = AXObserverCreate(pid, islandAXObserverCallback, &observer)
                guard status == .success, let observer,
                      AXObserverAddNotification(observer, application, kAXCreatedNotification as CFString,
                                                UnsafeMutableRawPointer(bitPattern: context)) == .success else { return nil }
                return IslandAXSession(observer: observer, application: application)
            }
            guard self.generation == generation else {
                if let next { await Self.remove(next) }
                return
            }
            starting = false
            guard let next else {
                scheduleRetry(remaining: remaining, generation: generation, onAttached: onAttached, onExit: onExit)
                return
            }
            session = next
            self.pid = pid
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(next.observer), .commonModes)
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak owner = self] in
                MainActor.assumeIsolated {
                    guard let owner, owner.generation == generation else { return }
                    owner.stop()
                    onExit()
                }
            }
            processSource = source
            source.resume()
            onAttached()
        }
    }

    private func scheduleRetry(remaining: Int, generation: Int,
                               onAttached: @escaping () -> Void, onExit: @escaping () -> Void) {
        guard remaining > 1, self.generation == generation else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == generation else { return }
            self.retry = nil
            self.attach(remaining: remaining - 1, generation: generation, onAttached: onAttached, onExit: onExit)
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200), execute: work)
    }

    func windows() async -> [IslandAXElement] {
        guard let session else { return [] }
        return await IslandAX.run {
            (IslandAX.value(session.application, kAXWindowsAttribute) as? [AXUIElement] ?? []).map { IslandAXElement(value: $0) }
        }
    }

    func observeRemoval(of elements: [IslandAXElement]) async {
        guard let session else { return }
        let context = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
        await IslandAX.run {
            for element in elements where IslandAX.setMessagingTimeout(element.value) {
                _ = AXObserverAddNotification(session.observer, element.value, kAXUIElementDestroyedNotification as CFString,
                                              UnsafeMutableRawPointer(bitPattern: context))
            }
        }
    }

    fileprivate func created(_ element: AXUIElement) {
        if !pendingElements.contains(where: { CFEqual($0.value, element) }) { pendingElements.append(IslandAXElement(value: element)) }
        guard flush == nil else { return }
        let generation = generation
        // Fixed from the first event: a busy event stream must not postpone hiding.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session != nil, self.generation == generation else { return }
            let elements = self.pendingElements
            self.pendingElements.removeAll()
            self.flush = nil
            Task {
                let windows = await IslandAX.run {
                    var windows: [IslandAXElement] = []
                    for element in elements {
                        if let window = IslandAX.containingWindow(element.value),
                           !windows.contains(where: { CFEqual($0.value, window) }) {
                            windows.append(IslandAXElement(value: window))
                        }
                    }
                    return windows
                }
                guard self.generation == generation else { return }
                for window in windows { self.onWindow?(window) }
            }
        }
        flush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(2), execute: work)
    }

    private static func remove(_ session: IslandAXSession) async {
        await IslandAX.run {
            if IslandAX.setMessagingTimeout(session.application) {
                AXObserverRemoveNotification(session.observer, session.application, kAXCreatedNotification as CFString)
            }
        }
    }

    func stop() {
        generation += 1; starting = false
        retry?.cancel(); retry = nil
        processSource?.cancel(); processSource = nil
        flush?.cancel(); flush = nil; pendingElements.removeAll()
        if let session {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(session.observer), .commonModes)
            Task { await Self.remove(session) }
        }
        session = nil; pid = nil
    }

    isolated deinit { stop() }
}

/// AX delivers observer callbacks on the run loop that owns the observer's source, which is the
/// main run loop here. Declaring the callback at file scope keeps it nonisolated: written inside an
/// `@IslandAXExecutor` closure, Swift 6 would infer that actor's isolation and abort on the first
/// callback when its executor check fails on the main thread.
private func islandAXObserverCallback(_ observer: AXObserver, _ element: AXUIElement,
                                      _ notification: CFString, _ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let address = UInt(bitPattern: context)
    let wrapped = IslandAXElement(value: element)
    let removed = CFEqual(notification, kAXUIElementDestroyedNotification as CFString)
    MainActor.assumeIsolated {
        guard let context = UnsafeMutableRawPointer(bitPattern: address) else { return }
        let owner = Unmanaged<IslandNotificationObserver>.fromOpaque(context).takeUnretainedValue()
        if removed { owner.onRemoved?(wrapped) }
        else { owner.created(wrapped.value) }
    }
}
