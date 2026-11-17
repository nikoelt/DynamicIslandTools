import AppKit
import ApplicationServices
import OSLog

/// Opens or clears a notification the way a click in Notification Centre does, without showing
/// Notification Centre. Only Notification Centre can hand an app the notification it posted, which
/// is how Mail, Spark and the rest open the exact item; once a banner has gone, its row there is the
/// only way in.
///
/// Notification Centre opens through its own accessibility action (the one VoiceOver uses). Its
/// window appears about 70 ms later, before its panel starts sliding in, and moves off screen as it
/// appears, so nothing is seen. Its rows stay pressable off screen. macOS makes a new window every
/// time it opens, so nothing needs putting back.
@MainActor
enum IslandCenterPress {
    enum Action { case open, clear }

    struct Target: Sendable {
        let app: String
        let title: String
        let body: String
    }

    private static let logger = Logger(subsystem: "MacTools.IslandNotifications", category: "center")
    private static let bundleIdentifier = "com.apple.notificationcenterui"

    /// True when Notification Centre had the notification and acted on it.
    static func perform(_ action: Action, on target: Target) async -> Bool {
        guard AXIsProcessTrusted(),
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first?.processIdentifier
        else { return false }
        let application = AXUIElementCreateApplication(pid)
        let wasOpen = IslandAX.value(application, "AXExpanded", timeout: 0.3) as? Bool == true
        var observer: AXObserver?
        if !wasOpen {
            // Without the observer the window could not be hidden in time: leave Notification Centre shut.
            guard AXObserverCreate(pid, islandCenterWindowCreated, &observer) == .success, let observer,
                  AXObserverAddNotification(observer, application, kAXWindowCreatedNotification as CFString, nil) == .success
            else { logger.error("Could not watch Notification Centre"); return false }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        defer {
            if let observer {
                AXObserverRemoveNotification(observer, application, kAXWindowCreatedNotification as CFString)
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
        }
        let app = IslandAXElement(value: application)
        let started = ProcessInfo.processInfo.systemUptime
        if !wasOpen {
            // The action reports an error although it opens the centre, so the window is what counts.
            _ = await IslandAX.run { AXUIElementPerformAction(app.value, "AXToggleUI" as CFString) }
        }
        let done = await IslandAX.run { () -> Bool in
            guard let row = findRow(app.value, target: target) else { return false }
            let names: Set<String> = action == .open ? [kAXPressAction as String] : IslandAX.centerAction("Close")
            return IslandAX.perform(anyOf: names, on: row)
        }
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        logger.notice("center \(action == .open ? "open" : "clear", privacy: .public) found=\(done, privacy: .public) ms=\(elapsed, privacy: .public) wasOpen=\(wasOpen, privacy: .public)")
        // A press closes the centre itself; anything else leaves it as it was found.
        if !wasOpen, !(done && action == .open) {
            _ = await IslandAX.run { AXUIElementPerformAction(app.value, "AXCloseNotificationCenter" as CFString) }
        }
        // Return once it has closed, so its closing isn't taken for the user opening it.
        if !wasOpen {
            for _ in 0..<20 where IslandAX.value(application, "AXExpanded", timeout: 0.3) as? Bool == true {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        return done
    }

    /// Waits for the centre's rows, then the notification: a single row, or inside its app's stack,
    /// which a press expands as it does on screen.
    @IslandAXExecutor
    private static func findRow(_ application: AXUIElement, target: IslandCenterPress.Target) -> AXUIElement? {
        // Rows before the stack was pressed; nil until then.
        var before: Int?
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        while ProcessInfo.processInfo.systemUptime < deadline {
            let rows = rows(application)
            if let row = rows.first(where: { $0.single && IslandCenterMatch.row($0.description, matchesApp: target.app,
                                                                                 title: target.title, body: target.body) }) {
                return row.element
            }
            if let before {
                // The stack opened and the notification isn't in it.
                if rows.count != before { return nil }
            } else if !rows.isEmpty {
                guard let stack = rows.first(where: { !$0.single && IslandCenterMatch.stack($0.description, isApp: target.app) }),
                      IslandAX.perform(kAXPressAction as String, on: stack.element) else { return nil }
                before = rows.count
            }
            usleep(40_000)
        }
        return nil
    }

    private struct Row {
        let element: AXUIElement
        let description: String
        let single: Bool
    }

    @IslandAXExecutor
    private static func rows(_ application: AXUIElement) -> [Row] {
        guard let window = (IslandAX.value(application, kAXWindowsAttribute as String, timeout: 0.3) as? [AXUIElement])?.first
        else { return [] }
        var found: [Row] = []
        var budget = 600
        func walk(_ element: AXUIElement, depth: Int) {
            budget -= 1
            guard budget > 0, depth < 14 else { return }
            let subrole = IslandAX.string(element, kAXSubroleAttribute)
            if IslandNotificationStyle(subrole: subrole) != nil {
                found.append(Row(element: element, description: IslandAX.string(element, kAXDescriptionAttribute), single: true))
                return
            }
            if IslandNotificationStyle(stackSubrole: subrole) != nil {
                found.append(Row(element: element, description: IslandAX.string(element, kAXDescriptionAttribute), single: false))
            }
            for child in IslandAX.children(element, timeout: 0.3) ?? [] { walk(child, depth: depth + 1) }
        }
        walk(window, depth: 0)
        return found
    }
}

/// Notification Centre's window appeared: off screen at once, before its panel draws.
private func islandCenterWindowCreated(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
                                       _ context: UnsafeMutableRawPointer?) {
    let minX = NSScreen.screens.map(\.frame.minX).min() ?? 0
    var point = CGPoint(x: minX - 100_000, y: -100_000)
    guard let value = AXValueCreate(.cgPoint, &point) else { return }
    AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
}
