import XCTest
@testable import IslandNotificationsPlugin

final class IslandMessagesChatTests: XCTestCase {
    private let arrival = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func message(app: String = "com.apple.MobileSMS", category: String = "IncomingMessageCategory.Madrid",
                         chat: String = "+61400000000", shownAs: String = "banner") -> String {
        "[\(app):00CC:1A2B-3C4D][record: <NotificationRecord app:\"\(app)\" ident:\"1A2B-3C4D\" "
            + "req:\"11111111-2222-3333-4444-555555555555\" uuid:\"00CC\" source:\"A1\" alertStyle:\"\(shownAs)\" "
            + "category:\"com.apple.messages.\(category)\" defaultActionURL:\"messages://open?groupid=\(chat)&source-id=ABCD\" "
            + "dismissAfterDefaultAction:true>] displaying as \(shownAs), body: <private>, summary: <private>"
    }

    private func line(_ offset: TimeInterval, chat: String = "+61400000000") -> IslandMessagesChat.Line {
        IslandMessagesChat.Line(date: arrival.addingTimeInterval(offset),
                             conversation: .init(identifier: chat, isGroup: false))
    }

    func testABannersLineNamesItsConversation() throws {
        let direct = try XCTUnwrap(IslandMessagesChat.line(message(), date: arrival))
        XCTAssertEqual(direct.conversation, .init(identifier: "+61400000000", isGroup: false,
                                                  openURL: URL(string: "messages://open?groupid=+61400000000&source-id=ABCD")))
        XCTAssertEqual(direct.request, "11111111-2222-3333-4444-555555555555")

        let photo = message(category: "IncomingFilesCategory.MadridGroup", chat: "chat123456789", shownAs: "alert")
        let group = try XCTUnwrap(IslandMessagesChat.line(photo, date: arrival)?.conversation)
        XCTAssertEqual(group.identifier, "chat123456789")
        XCTAssertTrue(group.isGroup)
    }

    func testAnotherAppCannotPoseAsMessages() {
        XCTAssertNil(IslandMessagesChat.line(message(app: "com.example.app"), date: arrival))
        let forged = "[com.example.app:00CC:1A2B] req:\"" + message() + "\""
        XCTAssertNil(IslandMessagesChat.line(forged, date: arrival))
    }

    func testTwoConversationsAtOnceAreBothRefused() {
        // Banners shown 1.8 s apart, each read a moment after it appeared.
        let shown = [line(0), line(1.8, chat: "+61411111111")]
        for delay in [0.05, 0.5] {
            for banner in [delay, 1.8 + delay] {
                XCTAssertEqual(IslandMessagesChat.decide(shown, arrival: arrival.addingTimeInterval(banner)), .severalConversations)
            }
        }
    }

    func testOnlyReadableLinesNearTheBannerCount() {
        XCTAssertEqual(IslandMessagesChat.decide([line(-10), line(8)], arrival: arrival), .noLine)
        XCTAssertEqual(IslandMessagesChat.decide([line(-0.2), line(1)], arrival: arrival),
                       .found(.init(identifier: "+61400000000", isGroup: false)))
        // A line that can't be read may be the banner's own, so the other one can't stand in for it.
        XCTAssertEqual(IslandMessagesChat.decide([line(-0.2), IslandMessagesChat.Line(date: arrival)], arrival: arrival), .unreadableLine)
    }
}
