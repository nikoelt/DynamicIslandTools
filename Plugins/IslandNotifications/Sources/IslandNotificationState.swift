import Foundation

// These decisions stay independent of AX and AppKit so failure boundaries can be tested.
enum IslandNotificationStyle: Equatable {
    case temporary, persistent

    init?(subrole: String) {
        switch subrole {
        case "AXNotificationCenterBanner": self = .temporary
        case "AXNotificationCenterAlert": self = .persistent
        default: return nil
        }
    }
}

enum IslandMovePolicy {
    static func originalPosition(position: CGPoint, prior: CGPoint?, desktopMinX: CGFloat,
                                 normalPosition: CGPoint) -> CGPoint {
        prior ?? (position.x < desktopMinX - 5000 ? normalPosition : position)
    }

    static func allowsRecovery(position: CGPoint?, desktopMinX: CGFloat,
                               notificationCount: Int, hasUnexpectedContent: Bool, complete: Bool) -> Bool {
        guard let position, position.x.isFinite, position.y.isFinite else { return false }
        return position.x < desktopMinX - 5000 && notificationCount > 0 && !hasUnexpectedContent && complete
    }

    static func allowsMove(enabled: Bool, trusted: Bool, hasNotch: Bool,
                           notificationCount: Int, hasUnexpectedContent: Bool, complete: Bool) -> Bool {
        enabled && trusted && hasNotch && notificationCount > 0 && !hasUnexpectedContent && complete
    }
}

struct IslandNotificationQueue<Item> {
    private(set) var current: Item?
    private(set) var waiting: [Item] = []

    mutating func append(_ item: Item) { waiting.append(item) }

    @discardableResult
    mutating func presentNext(blocked: Bool) -> Item? {
        guard !blocked, current == nil, !waiting.isEmpty else { return nil }
        let item = waiting.removeFirst()
        current = item
        return item
    }

    mutating func finish() { current = nil }
    mutating func removeAll() { current = nil; waiting.removeAll() }
}

struct IslandNotificationLifetime {
    private(set) var remaining: TimeInterval?
    private var paused = false
    private var lastUpdate: TimeInterval

    init(style: IslandNotificationStyle, now: TimeInterval) {
        remaining = style == .temporary ? 5 : nil
        lastUpdate = now
    }

    mutating func advance(to now: TimeInterval, paused: Bool) -> Bool {
        let elapsed = max(0, now - lastUpdate)
        lastUpdate = now
        let wasPaused = self.paused
        self.paused = paused
        guard let remaining else { return false }
        self.remaining = max(0, remaining - (wasPaused ? 0 : elapsed))
        return self.remaining == 0
    }
}
