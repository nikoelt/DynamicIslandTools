import Foundation
import MacToolsPluginKit

/// Everything the user set up, as one file: MacTools' preferences backup carries it, and the same
/// file is what Export and Import write and read. Whether drawing is switched on stays on this Mac.
struct DrawGesturesBackup: Codable, Equatable {
    static let version = 1
    static let maximumBytes = 512 * 1024
    static let maximumGestures = 200

    var version = Self.version
    var gestures: [DrawGesture]
    var disabledApps: [String]
    var feedbackStyle: String
    var trail: Bool

    /// Every part is checked before anything is written; anything unexpected rejects the file.
    static func decodeValidated(_ data: Data) -> Self? {
        guard data.count <= maximumBytes, let backup = try? JSONDecoder().decode(Self.self, from: data),
              backup.version == version,
              backup.gestures.count <= maximumGestures,
              backup.disabledApps.count <= 500,
              DrawFeedbackStyle(rawValue: backup.feedbackStyle) != nil,
              backup.gestures.allSatisfy({ gesture in
                  !gesture.pattern.isEmpty && gesture.samples.count <= DrawGesture.maximumSamples
                      && gesture.samples.allSatisfy { $0.count <= 512 && $0.allSatisfy { $0.count == 2 && $0.allSatisfy(\.isFinite) } }
              }) else { return nil }
        return backup
    }

    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(self)
    }
}

/// Gesturefy's own backup file (Settings, Gestures, Exclusions): its shapes are the same patterns,
/// so they come across exactly; its browser commands map to the built-ins that do the same.
enum GesturefyImport {
    struct Result {
        var gestures: [DrawGesture]
        /// Gesturefy commands with no counterpart here.
        var skipped: [String]
    }

    static func parse(_ data: Data) -> Result? {
        guard data.count <= 4 * 1024 * 1024,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let gestures = root["Gestures"] as? [[String: Any]] else { return nil }
        var result = Result(gestures: [], skipped: [])
        for entry in gestures.prefix(DrawGesturesBackup.maximumGestures) {
            guard let raw = entry["pattern"] as? [[Any]],
                  let command = (entry["command"] as? [String: Any])?["name"] as? String else { continue }
            let pattern = raw.compactMap { vector -> [Double]? in
                let values = vector.compactMap { ($0 as? NSNumber)?.doubleValue }
                return values.count == 2 && values.allSatisfy(\.isFinite) ? values : nil
            }
            guard !pattern.isEmpty, pattern.count <= 512 else { continue }
            guard let action = action(for: command) else { result.skipped.append(command); continue }
            let label = (entry["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            result.gestures.append(DrawGesture(name: label, pattern: pattern, action: action))
        }
        return result
    }

    static func action(for command: String) -> DrawAction? {
        switch command {
        case "NewTab": .builtIn(.newTabOrWindow)
        case "NewWindow": .keyboardShortcut(ShortcutBinding(keyCode: 0x2D, modifiers: [.command]))
        case "NewPrivateWindow": .keyboardShortcut(ShortcutBinding(keyCode: 0x23, modifiers: [.command, .shift]))
        case "CloseTab": .builtIn(.close)
        case "CloseWindow": .keyboardShortcut(ShortcutBinding(keyCode: 0x0D, modifiers: [.command, .shift]))
        case "RestoreTab": .builtIn(.reopenClosedTab)
        case "ReloadTab": .builtIn(.reload)
        case "PageBack": .builtIn(.back)
        case "PageForth": .builtIn(.forward)
        case "FocusRightTab": .builtIn(.nextTab)
        case "FocusLeftTab": .builtIn(.previousTab)
        case "MinimizeWindow": .builtIn(.minimize)
        case "ToggleFullscreen", "EnterFullscreen": .builtIn(.fullScreen)
        case "ZoomIn": .keyboardShortcut(ShortcutBinding(keyCode: 0x18, modifiers: [.command]))
        case "ZoomOut": .keyboardShortcut(ShortcutBinding(keyCode: 0x1B, modifiers: [.command]))
        case "ZoomReset": .keyboardShortcut(ShortcutBinding(keyCode: 0x1D, modifiers: [.command]))
        case "ScrollTop": .keyboardShortcut(ShortcutBinding(keyCode: 0x7E, modifiers: [.command]))
        case "ScrollBottom": .keyboardShortcut(ShortcutBinding(keyCode: 0x7D, modifiers: [.command]))
        default: nil
        }
    }
}
