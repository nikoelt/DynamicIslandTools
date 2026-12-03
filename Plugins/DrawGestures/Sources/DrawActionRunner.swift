import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MacToolsPluginKit
import OSLog

/// Runs a gesture's action in the app in front.
@MainActor
final class DrawActionRunner {
    var hostContext: TrackpadActionHostContext?
    private let logger = Logger(subsystem: "MacTools.DrawGestures", category: "action")
    private static let axQueue = DispatchQueue(label: "MacTools.DrawGestures.menu", qos: .userInitiated)

    enum Outcome { case sent, failed }

    let hiddenApps = DrawHiddenApps()

    /// Sends the action to `app`, and says whether it went: never into an app that is no longer in
    /// front, never a missing Apple Shortcut.
    func run(_ action: DrawAction, in app: NSRunningApplication, completion: @escaping @MainActor (Outcome) -> Void) {
        switch action {
        case let .builtIn(builtIn): run(builtIn, in: app, completion: completion)
        case let .keyboardShortcut(binding): completion(Self.stillInFront(app) && Self.post(binding) ? .sent : .failed)
        case let .keyTap(keyTap): completion(Self.stillInFront(app) && KeyboardKeyTapEventPoster.post(keyTap) ? .sent : .failed)
        case let .appleShortcut(name): Self.runShortcut(named: name, completion: completion)
        case let .macTools(reference):
            guard let hostContext else { completion(.failed); return }
            hostContext.execute(reference)
            completion(.sent)
        case .nothing: completion(.sent)
        }
    }

    private static func stillInFront(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    private func run(_ action: DrawBuiltInAction, in app: NSRunningApplication, completion: @escaping @MainActor (Outcome) -> Void) {
        let send: (Int, ShortcutModifiers) -> Void = { key, modifiers in
            completion(Self.stillInFront(app) && Self.post(key: key, modifiers) ? .sent : .failed)
        }
        switch action {
        case .newTabOrWindow:
            // ⌘T where the app's File menu has it (browsers, Finder, Terminal), ⌘N everywhere else.
            let pid = app.processIdentifier
            Self.axQueue.async {
                let hasNewTab = Self.fileMenuHasCommandT(pid: pid)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { send(hasNewTab ? kVK_ANSI_T : kVK_ANSI_N, [.command]) }
                }
            }
            return
        case .hide:
            guard Self.stillInFront(app), app.hide() else { completion(.failed); return }
            hiddenApps.hid(app)
            completion(.sent)
            return
        case .showLastHidden:
            completion(hiddenApps.showLast() ? .sent : .failed)
            return
        case .missionControl:
            let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
            completion(.sent)
            return
        default:
            break
        }
        switch action {
        case .close: send(kVK_ANSI_W, [.command])
        case .quit: send(kVK_ANSI_Q, [.command])
        case .reopenClosedTab: send(kVK_ANSI_T, [.command, .shift])
        case .previousTab: send(kVK_Tab, [.control, .shift])
        case .nextTab: send(kVK_Tab, [.control])
        case .back: send(kVK_ANSI_LeftBracket, [.command])
        case .forward: send(kVK_ANSI_RightBracket, [.command])
        case .reload: send(kVK_ANSI_R, [.command])
        case .minimize: send(kVK_ANSI_M, [.command])
        case .fullScreen: send(kVK_ANSI_F, [.command, .control])
        case .newTabOrWindow, .missionControl, .hide, .showLastHidden:
            break
        }
    }

    /// Whether the app's third menu (File, by convention) has an item for ⌘T. Matched by its
    /// command key, never its title, so it works in every language.
    nonisolated private static func fileMenuHasCommandT(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let bar = value(app, kAXMenuBarAttribute).map({ $0 as! AXUIElement }),
              let menus = value(bar, kAXChildrenAttribute) as? [AXUIElement], menus.count > 2,
              let items = (value(menus[2], kAXChildrenAttribute) as? [AXUIElement])?.first
                .flatMap({ value($0, kAXChildrenAttribute) as? [AXUIElement] }) else { return false }
        return items.contains { item in
            (value(item, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == "T"
                && (value(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? -1) == 0
        }
    }

    nonisolated private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, 0.15)
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    @discardableResult
    private static func post(key: Int, _ modifiers: ShortcutModifiers) -> Bool {
        post(ShortcutBinding(keyCode: UInt16(key), modifiers: modifiers))
    }

    /// Same posting as Trackpad Gestures' shortcuts: marked, so MacTools' own taps let it pass.
    @discardableResult
    static func post(_ binding: ShortcutBinding) -> Bool {
        guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: binding.keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: binding.keyCode, keyDown: false) else { return false }
        var flags: CGEventFlags = []
        if binding.modifiers.contains(.command) { flags.insert(.maskCommand) }
        if binding.modifiers.contains(.control) { flags.insert(.maskControl) }
        if binding.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if binding.modifiers.contains(.shift) { flags.insert(.maskShift) }
        keyDown.flags = flags
        keyUp.flags = flags
        MacToolsSyntheticInputEvent.mark(keyDown)
        MacToolsSyntheticInputEvent.mark(keyUp)
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    /// Runs an Apple Shortcuts shortcut with macOS's own `shortcuts` command, in the background.
    /// A shortcut renamed or deleted since it was chosen fails visibly instead of silently.
    static func runShortcut(named name: String, completion: @escaping @MainActor (Outcome) -> Void) {
        Task {
            let names = await shortcutNames()
            guard names.contains(name) else { completion(.failed); return }
            let launched = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                    process.arguments = ["run", name]
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = FileHandle.nullDevice
                    continuation.resume(returning: (try? process.run()) != nil)
                }
            }
            completion(launched ? .sent : .failed)
        }
    }

    /// The user's Apple Shortcuts, by name.
    static func shortcutNames() async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                process.arguments = ["list"]
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { continuation.resume(returning: []); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let names = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
                    .filter { !$0.isEmpty }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                continuation.resume(returning: names)
            }
        }
    }
}

/// The apps hidden while MacTools runs, most recent last, however they were hidden (a gesture, ⌘H,
/// the Dock or the app menu). An app shown again or quit leaves the list.
@MainActor
final class DrawHiddenApps {
    static let limit = 20
    private(set) var pids: [pid_t] = []
    private var observers: [NSObjectProtocol] = []

    private let center: NotificationCenter

    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.center = center
        observers.append(center.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = Self.pid(note)
            MainActor.assumeIsolated { if let pid { self?.hid(pid) } }
        })
        for name in [NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let pid = Self.pid(note)
                MainActor.assumeIsolated { if let pid { self?.pids.removeAll { $0 == pid } } }
            })
        }
    }

    nonisolated private static func pid(_ note: Notification) -> pid_t? {
        (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
    }

    deinit {
        for observer in observers { center.removeObserver(observer) }
    }

    func hid(_ app: NSRunningApplication) { hid(app.processIdentifier) }

    func hid(_ pid: pid_t) {
        pids.removeAll { $0 == pid }
        pids.append(pid)
        if pids.count > Self.limit { pids.removeFirst(pids.count - Self.limit) }
    }

    /// Shows the most recently hidden app that is still running and hidden, and brings it to the front.
    func showLast() -> Bool {
        while let pid = pids.popLast() {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, app.isHidden else { continue }
            app.unhide()
            // MacTools is never the active app, so macOS may decline a plain activate; opening the app
            // again activates it the way a Dock click does, without a new window when it has some.
            if !app.activate(), let url = app.bundleURL {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: nil)
            }
            return true
        }
        return false
    }
}
