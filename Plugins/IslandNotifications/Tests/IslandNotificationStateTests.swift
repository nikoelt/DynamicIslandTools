import XCTest
import ApplicationServices
@testable import IslandNotificationsPlugin

final class IslandNotificationStateTests: XCTestCase {
    func testFIFOBlocksForHoverPanelAndKeepsCurrentUntilFinished() {
        var queue = IslandNotificationQueue<String>()
        queue.append("first"); queue.append("second")
        XCTAssertNil(queue.presentNext(blocked: true))
        XCTAssertEqual(queue.waiting.count, 2)
        XCTAssertEqual(queue.presentNext(blocked: false), "first")
        XCTAssertNil(queue.presentNext(blocked: false))
        queue.finish()
        XCTAssertEqual(queue.presentNext(blocked: false), "second")
        queue.removeAll()
        XCTAssertNil(queue.current)
        XCTAssertTrue(queue.waiting.isEmpty)
    }

    func testOnlyKnownBannerStylesMayMoveAndAllSafetyGatesAreRequired() {
        XCTAssertEqual(IslandNotificationStyle(subrole: "AXNotificationCenterBanner"), .temporary)
        XCTAssertEqual(IslandNotificationStyle(subrole: "AXNotificationCenterAlert"), .persistent)
        XCTAssertNil(IslandNotificationStyle(subrole: "AXNotificationCenter"))
        XCTAssertTrue(IslandMovePolicy.allowsMove(enabled: true, trusted: true, hasNotch: true, notificationCount: 1, hasUnexpectedContent: false, complete: true))
        for gate in 0..<6 {
            XCTAssertFalse(IslandMovePolicy.allowsMove(enabled: gate != 0, trusted: gate != 1, hasNotch: gate != 2,
                                                     notificationCount: gate == 3 ? 0 : 1,
                                                     hasUnexpectedContent: gate == 4, complete: gate != 5))
        }
    }

    func testTemporaryTimePausesAndPersistentNeverExpires() {
        var temporary = IslandNotificationLifetime(style: .temporary, now: 10)
        XCTAssertFalse(temporary.advance(to: 12, paused: true))
        XCTAssertFalse(temporary.advance(to: 100, paused: true))
        XCTAssertEqual(temporary.remaining, 3)
        XCTAssertFalse(temporary.advance(to: 100, paused: false))
        XCTAssertFalse(temporary.advance(to: 102, paused: false))
        XCTAssertTrue(temporary.advance(to: 103, paused: false))
        var persistent = IslandNotificationLifetime(style: .persistent, now: 10)
        XCTAssertFalse(persistent.advance(to: 1000, paused: false))
        XCTAssertNil(persistent.remaining)
    }

    func testRestorePositionPreservesKnownOriginAndRecoversAnAlreadyHiddenWindow() {
        let normal = CGPoint(x: -8000, y: 400)
        let hidden = CGPoint(x: -108_000, y: -100_000)
        let original = CGPoint(x: -7900, y: 500)
        XCTAssertEqual(IslandMovePolicy.originalPosition(position: hidden, prior: nil, desktopMinX: -8000,
                                                         normalPosition: normal), normal)
        XCTAssertEqual(IslandMovePolicy.originalPosition(position: hidden, prior: original, desktopMinX: -8000,
                                                         normalPosition: normal), original)
        XCTAssertEqual(IslandMovePolicy.originalPosition(position: original, prior: nil, desktopMinX: -8000,
                                                         normalPosition: normal), original)
    }

    func testRecoveryRequiresOffscreenPositionAndSafeNotificationSnapshot() {
        let hidden = CGPoint(x: -108_000, y: -100_000)
        XCTAssertTrue(IslandMovePolicy.allowsRecovery(position: hidden, desktopMinX: -8000,
                                                     notificationCount: 1, hasUnexpectedContent: false, complete: true))
        for position in [nil, CGPoint(x: -13_000, y: 0), .zero, CGPoint(x: -.infinity, y: 0)] as [CGPoint?] {
            XCTAssertFalse(IslandMovePolicy.allowsRecovery(position: position, desktopMinX: -8000,
                                                          notificationCount: 1, hasUnexpectedContent: false, complete: true))
        }
        for gate in 0..<3 {
            XCTAssertFalse(IslandMovePolicy.allowsRecovery(position: hidden, desktopMinX: -8000,
                                                          notificationCount: gate == 0 ? 0 : 1,
                                                          hasUnexpectedContent: gate == 1, complete: gate != 2))
        }
    }

    private typealias Record = IslandMessagesChat.Record

    private func record(_ title: String, _ body: String, subtitle: String? = nil, thread: String = "any;-;+61400000000") -> Record {
        Record(title: title, subtitle: subtitle, body: body, thread: thread, link: "sms://open?address=+61400000000", identifier: "M1")
    }

    func testANotificationRecordNamesItsConversation() throws {
        let archive: [String: Any] = ["app": "com.apple.MobileSMS", "req": [
            "titl": "Alice", "body": "See you there", "thre": "any;-;+61400000000",
            "durl": "sms://open?address=+61400000000", "iden": "M1"
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
        let decoded = try XCTUnwrap(IslandMessagesChat.record(data))
        XCTAssertEqual(decoded, record("Alice", "See you there"))
        XCTAssertEqual(IslandMessagesChat.match([decoded], title: "Alice", body: "See you there"),
                       .found(.init(identifier: "+61400000000", isGroup: false, openURL: URL(string: "sms://open?address=+61400000000"))))
        // A record without a conversation is not one to reply to.
        let threadless = try PropertyListSerialization.data(fromPropertyList: ["req": ["titl": "Alice", "body": "Hi"]], format: .binary, options: 0)
        XCTAssertNil(IslandMessagesChat.record(threadless))
    }

    func testTheSameTextFromAnotherConversationMakesTheBannerAmbiguous() {
        let alice = record("Alex", "OK")
        let other = record("Alex", "OK", thread: "any;-;+61411111111")
        XCTAssertEqual(IslandMessagesChat.match([alice, other], title: "Alex", body: "OK"), .notFound)
        // Two records of one conversation (the same message on two services) still name it.
        guard case .found(let chat) = IslandMessagesChat.match([alice, alice], title: "Alex", body: "OK") else { return XCTFail() }
        XCTAssertEqual(chat.identifier, "+61400000000")
        // Someone else's record with other words is not a match at all.
        XCTAssertEqual(IslandMessagesChat.match([record("Sam", "OK")], title: "Alex", body: "OK"), .notFound)
    }

    func testAGroupBannerMatchesItsRecordWithTheGroupsName() {
        let group = record("Alex", "See you soon", subtitle: "Family", thread: "any;+;chat123456789")
        guard case .found(let chat) = IslandMessagesChat.match([group, record("Alex", "See you soon")],
                                                               title: "Alex", body: "Family\nSee you soon") else { return XCTFail() }
        XCTAssertEqual(chat.identifier, "chat123456789")
        XCTAssertTrue(chat.isGroup)
    }

    func testABannerShowsOnlyTheStartOfARecordWhenMacOSShortenedIt() {
        let shows = { (body: String, posted: String) in IslandMessagesChat.shows(self.record("Alex", posted), title: "Alex", body: body) }
        XCTAssertTrue(shows("See you tomorrow", "See you tomorrow"))
        XCTAssertFalse(shows("See you tomorrow", "See you tomorrow at noon"))
        XCTAssertTrue(shows("See you tomorrow at the…", "See you tomorrow at the station"))
        let long = String(repeating: "word ", count: 300)
        XCTAssertTrue(shows(String(long.prefix(1024)), long))
        XCTAssertFalse(shows("Hi…", "Hi there, how are you?"))
        // A photo's placeholder and line breaks aside, the words are compared.
        XCTAssertTrue(shows("Look at\nthis", "\u{FFFC}Look at this"))
    }

    func testClaudeChatIsUniqueOnlyWhileNoOtherChatHasItsTitle() {
        typealias Session = IslandClaudeTurnWatcher.DesktopSession
        let card = Session(localID: "local_a", title: "Fix the build", cliSessionIDs: ["cli-a"])
        let other = Session(localID: "local_b", title: "Notes", cliSessionIDs: ["cli-b"])
        let unique = IslandClaudeTurnWatcher.desktopChat(in: [card, other]) { $0.localID == "local_a" }
        XCTAssertEqual(unique?.title, "Fix the build")
        XCTAssertEqual(unique?.isUnique, true)
        // A chat opened later with the same title makes the card's chat ambiguous at send time.
        let later = Session(localID: "local_c", title: "Fix the build", cliSessionIDs: ["cli-c"])
        XCTAssertEqual(IslandClaudeTurnWatcher.desktopChat(in: [card, other, later]) { $0.localID == "local_a" }?.isUnique, false)
        // The session found by its Claude Code id, and a chat that has gone.
        XCTAssertEqual(IslandClaudeTurnWatcher.desktopChat(in: [card, other]) { $0.cliSessionIDs.contains("cli-b") }?.localID, "local_b")
        XCTAssertNil(IslandClaudeTurnWatcher.desktopChat(in: [other]) { $0.localID == "local_a" })
    }

    func testOnlyMacToolsOwnBannerShowingAClaudeTurnBecomesItsCard() {
        var posts = IslandClaudePosts()
        let chat = IslandClaudeChat(localID: "local_a", title: "Fix the build")
        let reply = "Done. The build passes:\n\nall 42 tests green."
        posts.add(chat, message: reply, posted: reply, requestID: "r1", at: 100)
        // A banner with its preview hidden shows neither the chat's title nor the reply.
        XCTAssertNil(posts.take(title: "MacTools", body: "Notification", fromMacTools: true, at: 101))
        // Another app's banner with the same title and text is not this turn.
        XCTAssertNil(posts.take(title: "Fix the build", body: "Done. The build passes: all 42 tests green.", fromMacTools: false, at: 101))
        // MacTools' own banner with other text is not this turn.
        XCTAssertNil(posts.take(title: "Fix the build", body: "Something else entirely", fromMacTools: true, at: 101))
        // The banner shortens and rewraps the reply; it still names the turn, once.
        XCTAssertEqual(posts.take(title: "Fix the build", body: "Done. The build passes: all 42…", fromMacTools: true, at: 102)?.chat, chat)
        XCTAssertNil(posts.take(title: "Fix the build", body: "Done. The build passes: all 42…", fromMacTools: true, at: 102))
    }

    func testAShortBannerMustShowTheWholePostedText() {
        var posts = IslandClaudePosts()
        let chat = IslandClaudeChat(localID: "local_a", title: "Notes")
        posts.add(chat, message: "Done. I saved the notes and the summary.", posted: "Done. I saved the notes and the summary.",
                  requestID: "r1", at: 0)
        // "Notes / Done." from anywhere, even MacTools, is not this turn: it shows only the start.
        XCTAssertNil(posts.take(title: "Notes", body: "Done.", fromMacTools: true, at: 1))
        XCTAssertNil(posts.take(title: "Notes", body: "Done.…", fromMacTools: true, at: 1))
        XCTAssertEqual(posts.take(title: "Notes", body: "Done. I saved the notes and the summary.", fromMacTools: true, at: 1)?.chat, chat)
    }

    func testTwoWaitingTurnsABannerCouldBeAreNeitherTaken() {
        var posts = IslandClaudePosts()
        let first = IslandClaudeChat(localID: "local_a", title: "Notes")
        let second = IslandClaudeChat(localID: "local_b", title: "Notes")
        posts.add(first, message: "Done. The first summary is ready.", posted: "Done. The first summary is ready.", requestID: "r1", at: 0)
        posts.add(second, message: "Done. The first draft is ready.", posted: "Done. The first draft is ready.", requestID: "r2", at: 0)
        // Shortened to a start both share: no card takes either reply.
        XCTAssertNil(posts.take(title: "Notes", body: "Done. The first…", fromMacTools: true, at: 1))
        XCTAssertEqual(posts.posts.count, 2)
        // The whole text tells them apart.
        XCTAssertEqual(posts.take(title: "Notes", body: "Done. The first draft is ready.", fromMacTools: true, at: 1)?.chat, second)
    }

    func testAReplysThinkingLineIsNotTheReply() {
        // Claude writes a reply with thinking as two turn-ending lines: the thinking, then the text.
        XCTAssertNil(IslandClaudeTranscriptReader.replyText([["type": "thinking", "thinking": "…"]], lastMessage: { "Earlier reply" }))
        XCTAssertEqual(IslandClaudeTranscriptReader.replyText([["type": "text", "text": "The reply"]], lastMessage: { nil }), "The reply")
        // A turn that ends after tools, with no text of its own, reports the last reply.
        XCTAssertEqual(IslandClaudeTranscriptReader.replyText([], lastMessage: { "Last reply" }), "Last reply")
    }

    func testAReplyAlreadyWaitingIsNotPostedAgainAndTwoChatsAreNotGuessed() {
        var posts = IslandClaudePosts()
        let chat = IslandClaudeChat(localID: "local_a", title: "Notes")
        let reply = "You're right, the threshold was too high."
        posts.add(chat, message: reply, posted: reply, requestID: "r1", at: 0)
        // The controller doesn't post a reply that already waits, so it shows once.
        XCTAssertTrue(posts.isWaiting(chat, message: reply))
        XCTAssertFalse(posts.isWaiting(IslandClaudeChat(localID: "local_b", title: "Notes"), message: reply))
        XCTAssertEqual(posts.take(title: "Notes", body: reply, fromMacTools: true, at: 1)?.requestID, "r1")
        // The same reply from two different chats with one title: neither is taken.
        posts.add(chat, message: reply, posted: reply, requestID: "r3", at: 2)
        posts.add(IslandClaudeChat(localID: "local_b", title: "Notes"), message: reply, posted: reply, requestID: "r4", at: 2)
        XCTAssertNil(posts.take(title: "Notes", body: reply, fromMacTools: true, at: 3))
    }

    func testAClaudeTurnMacOSRefusedOrThatNeverShowedIsNotTaken() {
        var posts = IslandClaudePosts()
        posts.add(IslandClaudeChat(localID: "local_a", title: "Notes"), message: "Saved the file.", posted: "Saved the file.",
                  requestID: "r1", at: 0)
        posts.remove(requestID: "r1")
        XCTAssertNil(posts.take(title: "Notes", body: "Saved the file.", fromMacTools: true, at: 1))
        posts.add(IslandClaudeChat(localID: "local_a", title: "Notes"), message: "Saved the file.", posted: "Saved the file.",
                  requestID: "r2", at: 0)
        // Focus kept the banner from showing; a later banner with the same text is not this turn.
        XCTAssertNil(posts.take(title: "Notes", body: "Saved the file.", fromMacTools: true, at: IslandClaudePosts.wait + 1))
    }

    func testAClaudeCardsBannerIsNotTakenForANewerNotification() {
        let element = AXUIElementCreateApplication(getpid())
        // The card shows the whole reply; its banner showed the start.
        let card = IslandNotification(element: element, window: element, originalPosition: .zero, style: .temporary,
                                      title: "Notes", body: "Done. The whole reply, with every paragraph.",
                                      identityHints: [], bannerTitle: "Notes", bannerBody: "Done. The whole…")
        XCTAssertFalse(card.bannerChanged(title: "Notes", body: "Done. The whole…"))
        XCTAssertTrue(card.bannerChanged(title: "Notes", body: "Something newer"))
    }

    @MainActor
    func testAnAlertAdoptedFromBeforeMacToolsSawItHasNoMessagesReply() {
        let element = AXUIElementCreateApplication(getpid())
        let notification = IslandNotification(element: element, window: element, originalPosition: .zero, style: .persistent,
                                              title: "Alice", body: "See you there", identityHints: [])
        notification.appURL = URL(fileURLWithPath: "/System/Applications/Messages.app")
        XCTAssertEqual(notification.canReply, IslandMessagesChat.isAvailable)
        notification.arrivalConfirmed = false
        XCTAssertFalse(notification.canReply)
    }
}
