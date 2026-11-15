import AppKit
import ApplicationServices
import OSLog

@MainActor
enum IslandAX {
    static func setMessagingTimeout(_ element: AXUIElement) {
        // Elements returned by AX reads and callbacks do not inherit the app timeout.
        AXUIElementSetMessagingTimeout(element, 0.05)
    }

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        setMessagingTimeout(element)
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String {
        value(element, attribute) as? String ?? ""
    }

    static func children(_ element: AXUIElement) -> [AXUIElement]? {
        setMessagingTimeout(element)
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

    static func isInvalid(_ element: AXUIElement) -> Bool {
        setMessagingTimeout(element)
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &result) == .invalidUIElement
    }

    static func position(_ element: AXUIElement) -> CGPoint? {
        guard let raw = value(element, kAXPositionAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        var point = CGPoint.zero
        guard AXValueGetType(value) == .cgPoint, AXValueGetValue(value, .cgPoint, &point),
              point.x.isFinite, point.y.isFinite else { return nil }
        return point
    }

    static func move(_ window: AXUIElement, to point: CGPoint) -> Bool {
        setMessagingTimeout(window)
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
    }

    static func perform(_ name: String, on element: AXUIElement) -> Bool {
        setMessagingTimeout(element)
        var raw: CFArray?
        guard AXUIElementCopyActionNames(element, &raw) == .success,
              let actions = raw as? [String],
              let action = actions.first(where: { $0 == name || $0.hasPrefix("Name:\(name)\n") }) else { return false }
        return AXUIElementPerformAction(element, action as CFString) == .success
    }

    static func isPositionSettable(_ window: AXUIElement) -> Bool {
        setMessagingTimeout(window)
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &settable) == .success && settable.boolValue
    }
}

@MainActor
final class IslandNotification {
    let element: AXUIElement
    let window: AXUIElement
    let originalPosition: CGPoint
    let style: IslandNotificationStyle
    let title: String
    let body: String
    let identityHints: [String]
    var appURL: URL?
    var appName: String?
    var appIcon: NSImage?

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

    func resolveIdentity() {
        // The probe exposes no app identity in its two static-text children. Use
        // only explicit AX metadata matching a real bundle/name; never guess from text.
        for hint in identityHints where !hint.isEmpty {
            let running = NSWorkspace.shared.runningApplications.first {
                $0.bundleIdentifier != "com.apple.notificationcenterui" &&
                    ($0.bundleIdentifier == hint || $0.localizedName == hint)
            }
            let url = running?.bundleURL ?? (hint.contains(".") ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: hint) : nil)
            guard let url, url.path != "/System/Library/CoreServices/NotificationCenter.app" else { continue }
            appURL = url
            appName = running?.localizedName ?? FileManager.default.displayName(atPath: url.path)
            appIcon = running?.icon ?? NSWorkspace.shared.icon(forFile: url.path)
            return
        }
    }
}

/// A complete structural read is required before moving a full-screen AX window.
@MainActor
struct IslandAXWindowSnapshot {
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

    init(window: AXUIElement) {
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
                groups.append(Group(element: element, style: style, title: text.first ?? "",
                                    body: text.dropFirst().joined(separator: "\n"), hints: hints))
                return
            }
            // Structural wrappers are allowed; history, controls and unrelated text aren't.
            guard [kAXWindowRole, kAXGroupRole, kAXScrollAreaRole].contains(role), subrole.isEmpty || subrole == "AXSystemDialog" else {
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
            unexpected = true; return
        }
        walk(window, depth: 0)
    }
}

@MainActor
final class IslandNotificationObserver {
    var onWindow: ((AXUIElement) -> Void)?
    private var observer: AXObserver?
    private var application: AXUIElement?
    private(set) var pid: pid_t?
    private var pendingWindows: [AXUIElement] = []
    private var flush: DispatchWorkItem?

    func start() -> Bool {
        guard observer == nil else { return true }
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleURL?.path == "/System/Library/CoreServices/NotificationCenter.app"
        }) else { return false }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        IslandAX.setMessagingTimeout(application)
        var observer: AXObserver?
        let status = AXObserverCreate(app.processIdentifier, { _, element, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<IslandNotificationObserver>.fromOpaque(context).takeUnretainedValue().created(element)
            }
        }, &observer)
        guard status == .success, let observer else { return false }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverAddNotification(observer, application, kAXCreatedNotification as CFString, context) == .success else { return false }
        self.observer = observer
        self.application = application
        pid = app.processIdentifier
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return true
    }

    var windows: [AXUIElement] {
        guard let application else { return [] }
        return IslandAX.value(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    private func created(_ element: AXUIElement) {
        guard let window = IslandAX.containingWindow(element) else { return }
        if !pendingWindows.contains(where: { CFEqual($0, window) }) { pendingWindows.append(window) }
        guard flush == nil else { return }
        // Fixed from the first event: a busy event stream must not postpone hiding.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.observer != nil else { return }
            let windows = self.pendingWindows
            self.pendingWindows.removeAll()
            self.flush = nil
            for window in windows { self.onWindow?(window) }
        }
        flush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(2), execute: work)
    }

    func stop() {
        flush?.cancel(); flush = nil; pendingWindows.removeAll()
        if let observer {
            if let application { AXObserverRemoveNotification(observer, application, kAXCreatedNotification as CFString) }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil; application = nil; pid = nil
    }

    isolated deinit { stop() }
}
