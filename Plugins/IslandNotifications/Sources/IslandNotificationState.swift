import Foundation
import OSLog
import SQLite3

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

/// Sends an inline reply through Messages' scripting interface, to the exact conversation macOS's
/// record of the notification names (`IslandMessagesChat`). Nothing is ever matched by name.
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

/// Finds the exact Messages conversation a banner belongs to, from macOS's own record of the
/// notification (`~/Library/Group Containers/group.com.apple.usernoted/db2/db`, read-only; needs
/// Full Disk Access for MacTools). Messages posts each notification with its conversation as the
/// thread ("any;-;+61400000000", "any;+;chat123456789") and the link it opens when clicked. The banner
/// shows only text, so its record is the one Messages delivered as the banner arrived with the same
/// title, group name and message, and every such record must name the same conversation. Nothing is
/// stored and nothing but the conversation leaves here.
enum IslandMessagesChat {
    struct Conversation: Equatable, Sendable {
        /// The part after the service: the person's number or address, or "chat123456789" for a group.
        let identifier: String
        let isGroup: Bool
        /// The link Messages itself opens for this notification.
        var openURL: URL?
    }

    enum Lookup: Equatable, Sendable {
        case found(Conversation)
        /// No record, or records naming different conversations, match the banner.
        case notFound
        /// The notification records can't be read (no Full Disk Access).
        case unavailable
    }

    /// What Messages posted, as macOS keeps it.
    struct Record: Equatable, Sendable {
        /// The sender, as the banner's title shows them.
        var title: String
        /// A group conversation's name.
        var subtitle: String?
        var body: String
        /// The conversation: "<service>;-;<number or address>" or "<service>;+;chat…".
        var thread: String
        var link: String?
        /// The notification's own identifier (Messages uses the message's).
        var identifier: String?
    }

    private static let logger = Logger(subsystem: "MacTools.IslandNotifications", category: "messages")

    /// macOS writes a notification's record about 5 s after its banner: read it then, and once more.
    static let readAfter: [TimeInterval] = [7, 10]
    /// A record counts for a banner delivered this close to it (seconds).
    static let deliveryWindow: TimeInterval = 5

    private static var databasePath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db").path
    }

    /// True when the notification records can be read (Full Disk Access granted).
    static var isAvailable: Bool {
        guard let db = open() else { return false }
        sqlite3_close(db)
        return true
    }

    private static func open() -> OpaquePointer? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        sqlite3_busy_timeout(db, 500)
        // Opening succeeds lazily; a query proves access.
        guard sqlite3_exec(db, "SELECT 1 FROM record LIMIT 1", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        return db
    }

    /// The conversation of the Messages banner with this title and body (the body's first line is a
    /// group's name), delivered at `arrival`. `hints`: the banner's own accessibility strings, only
    /// to log whether one of them is the notification's identifier.
    static func resolve(title: String, body: String, arrivedAt arrival: Date, hints: [String] = []) -> Lookup {
        guard let db = open() else { return .unavailable }
        defer { sqlite3_close(db) }
        let sql = """
        SELECT r.data FROM record r JOIN app a ON a.app_id = r.app_id
        WHERE lower(a.identifier) = 'com.apple.mobilesms' AND r.delivered_date >= ?1 AND r.delivered_date <= ?2
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return .notFound }
        defer { sqlite3_finalize(statement) }
        let seconds = arrival.timeIntervalSinceReferenceDate
        sqlite3_bind_double(statement, 1, seconds - deliveryWindow)
        sqlite3_bind_double(statement, 2, seconds + deliveryWindow)
        var records: [Record] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let blob = sqlite3_column_blob(statement, 0) else { continue }
            if let record = record(Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 0)))) { records.append(record) }
        }
        let matching = records.filter { shows($0, title: title, body: body) }
        let lookup = match(records, title: title, body: body)
        let bannerID = matching.contains { record in record.identifier.map(hints.contains) ?? false }
        if case .found = lookup {
            logger.notice("lookup records=\(records.count, privacy: .public) matching=\(matching.count, privacy: .public) bannerID=\(bannerID, privacy: .public)")
        } else {
            // Lengths only, to see why a banner and its record differ.
            let lengths = records.map { "\($0.title.count)/\(($0.subtitle ?? "").count)/\($0.body.count)" }.joined(separator: ",")
            logger.notice("lookup records=\(records.count, privacy: .public) matching=\(matching.count, privacy: .public) threads=\(Set(matching.map(\.thread)).count, privacy: .public) banner=\(title.count, privacy: .public)/\(body.count, privacy: .public) records=\(lengths, privacy: .public)")
        }
        return lookup
    }

    /// The banner's conversation among these records: every record that shows the banner names it.
    static func match(_ records: [Record], title: String, body: String) -> Lookup {
        let matching = records.filter { shows($0, title: title, body: body) }
        guard Set(matching.map(\.thread)).count == 1, let record = matching.first,
              var found = conversation(fromGUID: record.thread) else { return .notFound }
        found.openURL = record.link.flatMap(URL.init(string:))
        return .found(found)
    }

    /// The banner shows this record: the same sender, and the group's name (if any) over the same
    /// message. A banner macOS cut short (ending in "…", or at its 1,024-character limit) shows a long
    /// enough start of it.
    static func shows(_ record: Record, title: String, body: String) -> Bool {
        guard normalized(record.title) == normalized(title) else { return false }
        let shown = normalized(body)
        guard !shown.isEmpty else { return false }
        let posted = normalized([record.subtitle ?? "", record.body].filter { !$0.isEmpty }.joined(separator: "\n"))
        if shown == posted { return true }
        guard body.hasSuffix("…") || body.count == 1024 else { return false }
        let start = shown.trimmingCharacters(in: CharacterSet(charactersIn: "…").union(.whitespaces))
        return start.count >= 12 && posted.hasPrefix(start)
    }

    /// A record's request, as macOS archives it: "req" holds the title ("titl"), subtitle ("subt"),
    /// body, thread ("thre"), link ("durl") and identifier ("iden").
    static func record(_ data: Data) -> Record? {
        guard let archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let request = archive["req"] as? [String: Any],
              let thread = request["thre"] as? String, conversation(fromGUID: thread) != nil else { return nil }
        return Record(title: request["titl"] as? String ?? "", subtitle: request["subt"] as? String,
                      body: request["body"] as? String ?? "", thread: thread,
                      link: request["durl"] as? String, identifier: request["iden"] as? String)
    }

    /// "iMessage;+;chat123" → group "chat123"; "any;-;+61400000000" → one-to-one "+61400000000".
    static func conversation(fromGUID guid: String) -> Conversation? {
        let parts = guid.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1] == "+" || parts[1] == "-", !parts[2].isEmpty else { return nil }
        return Conversation(identifier: String(parts[2]), isGroup: parts[1] == "+")
    }

    /// Attachment placeholders (U+FFFC) aside, the words with their spacing evened out.
    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{FFFC}", with: " ")
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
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
