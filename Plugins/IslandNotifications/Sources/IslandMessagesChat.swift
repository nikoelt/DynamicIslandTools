import Foundation
import OSLog

/// Finds the exact Messages conversation a banner belongs to, from Notification Centre's own log.
/// As it shows a banner, Notification Centre logs a line naming the app, the message's identifier,
/// its category (group or one-to-one) and the link Messages opens when the notification is clicked,
/// which names the conversation ("messages://open?groupid=…"). The banner's line is the one logged
/// as it appeared. If another conversation's line is that close too, or a line that close can't be
/// read, there is no reply. Reading the log needs an administrator account. Nothing is stored, and
/// conversation identifiers and links are never logged.
enum IslandMessagesChat {
    struct Conversation: Equatable, Sendable {
        /// The person's number or address, or "chat123456789" for a group.
        let identifier: String
        let isGroup: Bool
        /// The link Messages itself opens for this notification.
        var openURL: URL?

        func isSame(as other: Conversation) -> Bool {
            identifier == other.identifier && isGroup == other.isGroup
        }
    }

    enum Lookup: Equatable, Sendable {
        case found(Conversation)
        /// No line, lines of different conversations, or a line that can't be read near the banner.
        case notFound
        /// Notification Centre's log can't be read (not an administrator account).
        case unavailable
    }

    struct Line: Equatable, Sendable {
        let date: Date
        /// Messages' identifier for the message: a random UUID, logged to check an answer afterwards.
        var request: String?
        var category: String?
        /// Nil when the line couldn't be read. It still counts, so that it can't be passed over in
        /// favour of another conversation's line.
        var conversation: Conversation?
    }

    enum Outcome: Equatable, Sendable {
        case found(Conversation)
        case noLine, severalConversations, unreadableLine

        var name: String {
            switch self {
            case .found: "found"
            case .noLine: "noLine"
            case .severalConversations: "severalConversations"
            case .unreadableLine: "unreadableLine"
            }
        }
    }

    /// A banner is read 0.03–1 s after its line. The window is wider on both sides, so two
    /// conversations' banners shown within about 2 s of each other refuse each other.
    static let before: TimeInterval = 2.5
    static let after: TimeInterval = 2
    /// Seconds after the banner that the log is read, once. A line takes about 0.7 s to become
    /// readable, so by then every line up to `after` seconds after the banner is there.
    static let readAfter: TimeInterval = 3

    private static let logger = Logger(subsystem: "MacTools.IslandNotifications", category: "messages")

    /// True when Notification Centre's log can be read. Checked once.
    static let isAvailable: Bool = {
        guard let store = try? OSLogStore.local() else { return false }
        return (try? store.getEntries(at: store.position(date: Date()),
                                      matching: NSPredicate(format: "processIdentifier == 0"))) != nil
    }()

    /// One of Notification Centre's "displaying as …" lines, if it is for Messages. The app is taken
    /// only from the start of the line, which other apps' identifiers and text can't reach.
    static func line(_ message: String, date: Date) -> Line? {
        guard message.lowercased().hasPrefix("[com.apple.mobilesms:"), message.contains("] displaying as ") else { return nil }
        var line = Line(date: date)
        line.request = field("req", in: message).flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
        guard let category = field("category", in: message), category.hasPrefix("com.apple.messages.") else { return line }
        line.category = category
        guard let text = field("defaultActionURL", in: message), let link = URLComponents(string: text),
              link.scheme == "messages", link.host == "open",
              let ids = link.queryItems?.filter({ $0.name == "groupid" }), ids.count == 1,
              let identifier = ids[0].value, !identifier.isEmpty else { return line }
        line.conversation = Conversation(identifier: identifier, isGroup: category.hasSuffix("Group"), openURL: URL(string: text))
        return line
    }

    private static func field(_ name: String, in message: String) -> String? {
        guard let start = message.range(of: " \(name):\""),
              let end = message[start.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(message[start.upperBound..<end])
    }

    static func nearby(_ lines: [Line], arrival: Date) -> [Line] {
        lines.filter { (-after...before).contains(arrival.timeIntervalSince($0.date)) }
    }

    /// The banner's conversation, only when every line near its arrival names that one conversation.
    static func decide(_ lines: [Line], arrival: Date) -> Outcome {
        let near = nearby(lines, arrival: arrival)
        guard let first = near.first else { return .noLine }
        guard let conversation = first.conversation, near.allSatisfy({ $0.conversation != nil }) else { return .unreadableLine }
        return near.allSatisfy { $0.conversation?.isSame(as: conversation) == true } ? .found(conversation) : .severalConversations
    }

    /// Notification Centre's lines since `start`. `pid` is the Notification Centre whose banners the
    /// island reads, so another process writing the same words isn't read.
    static func lines(since start: Date, pid: pid_t) throws -> [Line] {
        let store = try OSLogStore.local()
        let predicate = NSPredicate(format: "processIdentifier == %d AND subsystem == %@ AND category == %@ AND composedMessage CONTAINS %@",
                                    pid, "com.apple.unc", "banner", "displaying as ")
        return try store.getEntries(at: store.position(date: start), matching: predicate).compactMap { entry in
            guard entry.date >= start else { return nil }
            return line(entry.composedMessage, date: entry.date)
        }
    }

    /// The conversation of the Messages banner that arrived at `arrival`, read `readAfter` seconds
    /// after it. Logs the outcome with each nearby line's offset, message identifier and category.
    static func resolve(arrival: Date, pid: pid_t) -> Lookup {
        let began = Date()
        let found: [Line]
        do {
            found = try lines(since: arrival.addingTimeInterval(-before), pid: pid)
        } catch {
            let error = error as NSError
            logger.notice("lookup failed domain=\(error.domain, privacy: .public) code=\(error.code, privacy: .public)")
            return .unavailable
        }
        let outcome = decide(found, arrival: arrival)
        let details = nearby(found, arrival: arrival).map { line in
            "\(Int(arrival.timeIntervalSince(line.date) * 1000))ms/\(line.request ?? "-")/\(line.category ?? "-")"
        }.joined(separator: ",")
        let took = Int(Date().timeIntervalSince(began) * 1000)
        logger.notice("lookup outcome=\(outcome.name, privacy: .public) took=\(took, privacy: .public)ms lines=\(details, privacy: .public)")
        if case .found(let conversation) = outcome { return .found(conversation) }
        return .notFound
    }
}
