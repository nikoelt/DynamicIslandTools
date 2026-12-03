import Foundation
import OSLog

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

    /// A grouped stack of banners or alerts (macOS 27 NotificationCenter has both subroles).
    init?(stackSubrole subrole: String) {
        switch subrole {
        case "AXNotificationCenterBannerStack": self = .temporary
        case "AXNotificationCenterAlertStack": self = .persistent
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

    /// Removes waiting items that match, returning them.
    @discardableResult
    mutating func removeWaiting(where shouldRemove: (Item) -> Bool) -> [Item] {
        let removed = waiting.filter(shouldRemove)
        waiting.removeAll(where: shouldRemove)
        return removed
    }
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


/// How an inline reply ended (Messages or Claude).
enum IslandReplyOutcome: Equatable, Sendable {
    case sent
    /// Messages: the banner's conversation wasn't found, or Messages has no such chat.
    case noConversation
    /// MacTools is not allowed to control Messages (Privacy & Security > Automation).
    case notAuthorized
    /// Claude: that chat already has unsent text in its message box.
    case claudeDraft
    /// Claude: more than one open chat has this title.
    case ambiguousChat
    case failed
}

/// Sends an inline reply through Messages' scripting interface, to the exact conversation
/// Notification Centre logged for the banner (`IslandMessagesChat`). Nothing is ever matched by name.
enum IslandMessagesReply {
    /// The reply and the conversation travel as script arguments, never as script source.
    /// Every service's copy of one conversation (iMessage, SMS, RCS, any) has an id ending with the
    /// same identifier, and the ";+;" / ";-;" marker says group or one-to-one.
    private static let script = """
    on run argv
        set theText to item 1 of argv
        set theSuffix to ";" & (item 2 of argv)
        set theMarker to ";" & (item 3 of argv) & ";"
        tell application "Messages"
            -- Send to the chat itself (not "chat id ..."), preferring iMessage, then any, RCS, SMS.
            set chosenChat to missing value
            set chosenRank to 99
            repeat with c in (every chat)
                set chatID to (id of c) as text
                if chatID ends with theSuffix and chatID contains theMarker then
                    set rank to 5
                    if chatID starts with "iMessage;" then set rank to 1
                    if chatID starts with "any;" then set rank to 2
                    if chatID starts with "RCS;" then set rank to 3
                    if chatID starts with "SMS;" then set rank to 4
                    if rank < chosenRank then
                        set chosenRank to rank
                        set chosenChat to contents of c
                    end if
                end if
            end repeat
            if chosenChat is missing value then return "none"
            send theText to chosenChat
            return "sent"
        end tell
    end run
    """

    static func send(_ text: String, toChat chat: IslandMessagesChat.Conversation) async -> IslandReplyOutcome {
        let (status, output, errors) = await run([text, chat.identifier, chat.isGroup ? "+" : "-"])
        if status == 0 { return output == "sent" ? .sent : .noConversation }
        // The AppleScript error number only, never the reply text.
        let code = errors.range(of: #"\(-?\d+\)"#, options: .regularExpression).map { String(errors[$0]) } ?? "none"
        logger.notice("send failed status=\(status, privacy: .public) error=\(code, privacy: .public)")
        return errors.contains("-1743") ? .notAuthorized : .failed
    }

    private static let logger = Logger(subsystem: "MacTools.IslandNotifications", category: "messages")

    private static func run(_ arguments: [String]) async -> (Int32, String, String) {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            // "--" ends osascript's options, so a reply starting with "-" stays an argument.
            process.arguments = ["-e", script, "--"] + arguments
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.terminationHandler = { process in
                let out = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let err = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                continuation.resume(returning: (process.terminationStatus, out, err))
            }
            do { try process.run() } catch { continuation.resume(returning: (-1, "", "")); return }
            // Messages (or its first-use permission prompt) must not leave the card sending forever.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20) {
                if process.isRunning { process.terminate() }
            }
        }
    }
}

/// Claude turns posted as MacTools notifications, each waiting for its banner. A banner becomes a
/// Claude card only when MacTools itself posted it (its app is MacTools), it shows the chat's title
/// and the text that was posted, and exactly one waiting turn fits; the controller then confirms
/// macOS delivered that very request. Anything else keeps the banner's own content. Focus can keep
/// the banner from showing at all, and hidden previews show neither, so both are honoured as for
/// any app.
struct IslandClaudePosts {
    struct Post: Equatable {
        let chat: IslandClaudeChat
        /// The whole reply, which the card shows.
        let message: String
        /// What the notification carried: the start of the reply.
        let posted: String
        /// The notification request's identifier, checked against Notification Centre's delivered list.
        let requestID: String
        let postedAt: TimeInterval
    }

    /// How long a post waits for its banner (system uptime seconds).
    static let wait: TimeInterval = 30
    /// A shortened banner ("…") must still show at least this much of the posted text.
    static let minimumShortenedMatch = 12
    private(set) var posts: [Post] = []

    mutating func add(_ chat: IslandClaudeChat, message: String, posted: String, requestID: String, at now: TimeInterval) {
        prune(now)
        posts.append(Post(chat: chat, message: message, posted: posted, requestID: requestID, postedAt: now))
        if posts.count > 8 { posts.removeFirst(posts.count - 8) }
    }

    /// The same reply of the same chat already waits: it is not posted twice.
    func isWaiting(_ chat: IslandClaudeChat, message: String) -> Bool {
        posts.contains { $0.chat.localID == chat.localID && $0.message == message }
    }

    /// A request macOS refused (no permission, or an error) has no banner to wait for.
    mutating func remove(requestID: String) {
        posts.removeAll { $0.requestID == requestID }
    }

    /// The post this banner shows, taken so no other banner can claim it. `fromMacTools`: the
    /// banner's app is MacTools itself. None when no post, or more than one, fits.
    mutating func take(title: String, body: String, fromMacTools: Bool, at now: TimeInterval) -> Post? {
        prune(now)
        guard fromMacTools else { return nil }
        let shown = Self.normalized(body)
        let matching = posts.indices.filter { posts[$0].chat.title == title && Self.shows(shown, Self.normalized(posts[$0].posted)) }
        guard matching.count == 1 else { return nil }
        return posts.remove(at: matching[0])
    }

    /// The banner shows the posted text whole, or shortened with "…" after a long enough start.
    private static func shows(_ shown: String, _ posted: String) -> Bool {
        guard !shown.isEmpty else { return false }
        if shown == posted { return true }
        guard shown.hasSuffix("…") else { return false }
        let start = shown.trimmingCharacters(in: CharacterSet(charactersIn: "…").union(.whitespaces))
        return start.count >= minimumShortenedMatch && posted.hasPrefix(start)
    }

    private mutating func prune(_ now: TimeInterval) {
        posts.removeAll { now - $0.postedAt > Self.wait }
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}
