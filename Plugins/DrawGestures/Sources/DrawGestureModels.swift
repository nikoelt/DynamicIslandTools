import Foundation
import MacToolsPluginKit

/// Actions most gestures need, which adapt to the app in front so no per-app setup is needed.
enum DrawBuiltInAction: String, Codable, CaseIterable, Sendable {
    case newTabOrWindow, close, quit, reopenClosedTab
    case previousTab, nextTab, back, forward, reload
    case minimize, fullScreen, missionControl
    /// Hide the app in front; Show Last Hidden brings back the most recent one, ⌘H included.
    case hide, showLastHidden

    enum Group: CaseIterable { case tabsAndWindows, navigation, system }

    var group: Group {
        switch self {
        case .newTabOrWindow, .close, .quit, .reopenClosedTab, .minimize, .fullScreen, .hide, .showLastHidden: .tabsAndWindows
        case .previousTab, .nextTab, .back, .forward, .reload: .navigation
        case .missionControl: .system
        }
    }

    var systemImage: String {
        switch self {
        case .newTabOrWindow: "plus.square.on.square"
        case .close: "xmark.square"
        case .quit: "power"
        case .reopenClosedTab: "arrow.uturn.backward.square"
        case .previousTab: "arrow.left.to.line"
        case .nextTab: "arrow.right.to.line"
        case .back: "chevron.backward"
        case .forward: "chevron.forward"
        case .reload: "arrow.clockwise"
        case .minimize: "minus.square"
        case .fullScreen: "arrow.up.left.and.arrow.down.right"
        case .missionControl: "rectangle.3.group"
        case .hide: "eye.slash"
        case .showLastHidden: "eye"
        }
    }
}

/// What a gesture runs.
enum DrawAction: Codable, Equatable, Hashable, Sendable {
    case builtIn(DrawBuiltInAction)
    case keyboardShortcut(ShortcutBinding)
    case keyTap(KeyboardKeyTap)
    /// An Apple Shortcuts shortcut, by name.
    case appleShortcut(String)
    case macTools(ActionReference)
    /// Used by per-app overrides: the gesture does nothing in that app.
    case nothing

    private enum CodingKeys: String, CodingKey { case kind, builtIn, shortcut, keyTap, name, reference }
    private enum Kind: String, Codable { case builtIn, keyboardShortcut, keyTap, appleShortcut, macTools, nothing }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .builtIn: self = .builtIn(try container.decode(DrawBuiltInAction.self, forKey: .builtIn))
        case .keyboardShortcut: self = .keyboardShortcut(try container.decode(ShortcutBinding.self, forKey: .shortcut))
        case .keyTap: self = .keyTap(try container.decode(KeyboardKeyTap.self, forKey: .keyTap))
        case .appleShortcut: self = .appleShortcut(try container.decode(String.self, forKey: .name))
        case .macTools: self = .macTools(try container.decode(ActionReference.self, forKey: .reference))
        case .nothing: self = .nothing
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .builtIn(action): try container.encode(Kind.builtIn, forKey: .kind); try container.encode(action, forKey: .builtIn)
        case let .keyboardShortcut(binding): try container.encode(Kind.keyboardShortcut, forKey: .kind); try container.encode(binding, forKey: .shortcut)
        case let .keyTap(keyTap): try container.encode(Kind.keyTap, forKey: .kind); try container.encode(keyTap, forKey: .keyTap)
        case let .appleShortcut(name): try container.encode(Kind.appleShortcut, forKey: .kind); try container.encode(name, forKey: .name)
        case let .macTools(reference): try container.encode(Kind.macTools, forKey: .kind); try container.encode(reference, forKey: .reference)
        case .nothing: try container.encode(Kind.nothing, forKey: .kind)
        }
    }
}

/// One drawn shape and what it runs, either in all apps or in one app, as Apple's App Shortcuts
/// belong to All Applications or to a single app. In that app, its own gestures win.
struct DrawGesture: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// Optional; the action's name is shown when empty.
    var name: String = ""
    /// Gesturefy pattern recorded from the user's drawing or a template.
    var pattern: GesturePattern = []
    /// More drawings of the same shape ("Draw again to improve"); the closest sample wins.
    var variants: [GesturePattern] = []
    static let maximumSamples = 5
    /// `.nothing` is allowed for an app gesture: the shape does nothing in that app.
    var action: DrawAction?
    /// The app's bundle identifier; nil means All Apps.
    var app: String?

    var isReady: Bool { !pattern.isEmpty && action != nil }

    /// Every sample of the shape, the first one first.
    var samples: [GesturePattern] { [pattern] + variants }

    private enum CodingKeys: String, CodingKey { case id, name, pattern, variants, action, app, defaultAction, overrides, shortcut, keyTap }

    init(id: UUID = UUID(), name: String = "", pattern: GesturePattern = [], action: DrawAction? = nil, app: String? = nil) {
        self.id = id; self.name = name; self.pattern = pattern; self.action = action; self.app = app
    }

    /// Per-app exceptions saved by the previous version, to become gestures of their own.
    fileprivate(set) var legacyOverrides: [String: DrawAction] = [:]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        pattern = try container.decodeIfPresent(GesturePattern.self, forKey: .pattern) ?? []
        variants = try container.decodeIfPresent([GesturePattern].self, forKey: .variants) ?? []
        app = try container.decodeIfPresent(String.self, forKey: .app)
        legacyOverrides = try container.decodeIfPresent([String: DrawAction].self, forKey: .overrides) ?? [:]
        if let action = try container.decodeIfPresent(DrawAction.self, forKey: .action) {
            self.action = action
        } else if let action = try container.decodeIfPresent(DrawAction.self, forKey: .defaultAction) {
            self.action = action
        } else if let binding = try container.decodeIfPresent(ShortcutBinding.self, forKey: .shortcut) {
            action = .keyboardShortcut(binding)
        } else if let keyTap = try container.decodeIfPresent(KeyboardKeyTap.self, forKey: .keyTap) {
            action = .keyTap(keyTap)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(pattern, forKey: .pattern)
        if !variants.isEmpty { try container.encode(variants, forKey: .variants) }
        try container.encodeIfPresent(action, forKey: .action)
        try container.encodeIfPresent(app, forKey: .app)
    }

    static func == (lhs: DrawGesture, rhs: DrawGesture) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.pattern == rhs.pattern && lhs.variants == rhs.variants
            && lhs.action == rhs.action && lhs.app == rhs.app
    }
}

/// What a stroke resolves to in the app it was drawn in.
enum DrawResolution: Equatable {
    case run(DrawGesture, DrawAction)
    /// An app gesture set to Do Nothing: matched on purpose, runs nothing.
    case doNothing(DrawGesture)
    /// Two of the app's (or All Apps') gestures fit about equally: run neither.
    case ambiguous
    case none

    /// The app's own gestures first, then All Apps, as App Shortcuts. An ambiguous match among
    /// the app's gestures stops there: falling through could run a different All Apps action.
    static func resolve(_ pattern: GesturePattern, gestures: [DrawGesture], app: String?) -> DrawResolution {
        let scopes: [String?] = app.map { [$0, nil] } ?? [nil]
        for scope in scopes {
            let pool = gestures.filter { $0.isReady && $0.app == scope }
            let candidates = pool.flatMap { gesture in gesture.samples.map { (id: gesture.id, pattern: $0) } }
            switch GesturefyMatcher.match(pattern, in: candidates) {
            case let .match(id):
                guard let gesture = pool.first(where: { $0.id == id }), let action = gesture.action else { return .none }
                return action == .nothing ? .doNothing(gesture) : .run(gesture, action)
            case .ambiguous:
                return .ambiguous
            case .none:
                continue
            }
        }
        return .none
    }
}

/// How a gesture shows at the island.
enum DrawFeedbackStyle: String, CaseIterable, Sendable {
    /// A square out of the island, the stroke large (default).
    case stamp
    /// A wide short bar under the island.
    case plate
    /// Wings beside the island.
    case compact
}

@MainActor
enum DrawGestureStore {
    private enum Key {
        static let enabled = "enabled"
        static let trail = "trail"
        static let gestures = "gestures"
        static let disabledApps = "disabledApps"
        static let starterOffered = "starterOffered"
        static let feedbackStyle = "feedbackStyle"
    }

    static func enabled(_ storage: any PluginStorage) -> Bool { storage.bool(forKey: Key.enabled) }
    static func setEnabled(_ value: Bool, _ storage: any PluginStorage) { storage.set(value, forKey: Key.enabled) }

    static func trail(_ storage: any PluginStorage) -> Bool { storage.object(forKey: Key.trail) as? Bool ?? true }
    static func setTrail(_ value: Bool, _ storage: any PluginStorage) { storage.set(value, forKey: Key.trail) }

    static func starterOffered(_ storage: any PluginStorage) -> Bool { storage.bool(forKey: Key.starterOffered) }
    static func setStarterOffered(_ storage: any PluginStorage) { storage.set(true, forKey: Key.starterOffered) }

    static func feedbackStyle(_ storage: any PluginStorage) -> DrawFeedbackStyle {
        storage.string(forKey: Key.feedbackStyle).flatMap(DrawFeedbackStyle.init(rawValue:)) ?? .stamp
    }

    static func setFeedbackStyle(_ value: DrawFeedbackStyle, _ storage: any PluginStorage) {
        storage.set(value.rawValue, forKey: Key.feedbackStyle)
    }

    static func disabledApps(_ storage: any PluginStorage) -> Set<String> {
        Set(storage.stringArray(forKey: Key.disabledApps) ?? [])
    }

    static func setDisabledApps(_ value: Set<String>, _ storage: any PluginStorage) {
        storage.set(value.sorted(), forKey: Key.disabledApps)
    }

    static func gestures(_ storage: any PluginStorage) -> [DrawGesture] {
        guard let data = storage.data(forKey: Key.gestures),
              let value = try? JSONDecoder().decode([DrawGesture].self, from: data) else { return [] }
        // The previous version kept per-app exceptions on a gesture; each becomes an app gesture.
        var gestures: [DrawGesture] = []
        for var gesture in value {
            let overrides = gesture.legacyOverrides
            gesture.legacyOverrides = [:]
            gestures.append(gesture)
            for (bundleID, action) in overrides.sorted(by: { $0.key < $1.key }) {
                gestures.append(DrawGesture(name: gesture.name, pattern: gesture.pattern, action: action, app: bundleID))
            }
        }
        return gestures
    }

    static func setGestures(_ value: [DrawGesture], _ storage: any PluginStorage) {
        storage.set(try? JSONEncoder().encode(value), forKey: Key.gestures)
    }
}
