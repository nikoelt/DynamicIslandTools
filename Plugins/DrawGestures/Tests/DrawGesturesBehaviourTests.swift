import XCTest
import AppKit
import CoreGraphics
import MacToolsPluginKit
@testable import DrawGesturesPlugin

@MainActor
final class DrawGesturesBehaviourTests: XCTestCase {
    private final class Collector: DrawStrokeDelegate {
        var ended: [[CGPoint]] = []
        var began = 0
        func strokeBegan(at point: CGPoint) { began += 1 }
        func strokeMoved(to point: CGPoint) {}
        func strokeEnded(points: [CGPoint]) { ended.append(points) }
        var strokes: [[CGPoint]] { ended.filter { !$0.isEmpty } }
    }

    private func recognizer() -> (DrawStrokeRecognizer, Collector) {
        let recognizer = DrawStrokeRecognizer(), collector = Collector()
        recognizer.delegate = collector
        recognizer.enabled = true
        return (recognizer, collector)
    }

    /// Three fingers at `y` (and `x` offsets), with the given identifiers, on `device`.
    private func frame(_ ids: [Int], y: [Double], x: [Double]? = nil, device: UInt64 = 1) -> TrackpadSensorFrame {
        TrackpadSensorFrame(deviceID: device, timestamp: 0, contacts: ids.enumerated().map { index, id in
            TrackpadSensorContact(identifier: id, x: x?[index] ?? 0.4 + Double(index) * 0.05, y: y[index])
        })
    }

    private func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

    /// The island's views are reused, so a stroke that matches nothing must not show the name the
    /// previous stroke left behind.
    func testAStrokeThatMatchesNothingShowsNoName() {
        let close = DrawFeedbackAction(symbol: "xmark.square", title: "Close Tab or Window")
        let stamp = DrawExpandedFeedback(shape: .stamp), compact = DrawGestureFeedback()
        for (feedback, shown) in [(stamp as DrawFeedbackPresenting, { stamp.shownTitle }),
                                  (compact as DrawFeedbackPresenting, { compact.shownTitle })] {
            feedback.begin()
            feedback.update(points: [], action: close)
            XCTAssertEqual(shown(), close.title)
            feedback.end()
            feedback.begin()
            feedback.update(points: [.zero, CGPoint(x: -100, y: 0)], action: nil)
            XCTAssertEqual(shown(), "")
            feedback.end()
        }
    }

    func testTinyStrokesAndPalmsRunNothing() {
        let (r, c) = recognizer()
        var t = 0.0
        // A short twitch: past the start distance but under the minimum length.
        for step in 0...6 { t += 0.01; r.record(frame([1, 2, 3], y: Array(repeating: 0.6 - Double(step) * 0.012, count: 3)), now: t) }
        r.record(frame([], y: []), now: t + 0.01)
        // A palm: two fingers rest while one slides far.
        for step in 0...20 { t += 0.01; r.record(frame([1, 2, 3], y: [0.5, 0.5, 0.8 - Double(step) * 0.03]), now: t) }
        r.record(frame([], y: []), now: t + 0.01)
        flush()
        XCTAssertTrue(c.strokes.isEmpty)
    }

    func testHiddenAppsComeBackMostRecentFirstAndLeaveWhenShown() {
        let center = NotificationCenter()
        let hidden = DrawHiddenApps(center: center)
        let me = NSRunningApplication.current
        hidden.hid(101); hidden.hid(102); hidden.hid(101)
        XCTAssertEqual(hidden.pids, [102, 101], "hiding again moves an app to the end")
        hidden.hid(me)
        center.post(name: NSWorkspace.didUnhideApplicationNotification, object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: me])
        XCTAssertEqual(hidden.pids, [102, 101], "an app shown some other way leaves the list")
        // Neither pid is a running hidden app, so there is nothing to show.
        XCTAssertFalse(hidden.showLast())
        XCTAssertTrue(hidden.pids.isEmpty)
    }

    func testEverydayTouchesNeverShowTheIsland() {
        let (r, c) = recognizer()
        var t = 0.0
        func contacts(_ values: [(Int, Double, Double)]) -> TrackpadSensorFrame {
            TrackpadSensorFrame(deviceID: 1, timestamp: 0, contacts: values.map { TrackpadSensorContact(identifier: $0.0, x: $0.1, y: $0.2) })
        }
        // Two fingers scrolling while the thumb rests, rolling a little with the hand.
        for step in 0...30 {
            t += 0.01
            let y = 0.8 - Double(step) * 0.015
            r.record(contacts([(1, 0.45, y), (2, 0.5, y), (9, 0.2, 0.2 - Double(step) * 0.001)]), now: t)
        }
        r.record(frame([], y: []), now: t + 0.01)
        // A resting hand drifting slowly across the trackpad.
        for step in 0...200 { t += 0.01; r.record(frame([1, 2, 3], y: Array(repeating: 0.7 - Double(step) * 0.0015, count: 3)), now: t) }
        r.record(frame([], y: []), now: t + 0.01)
        // A four-finger swipe whose fourth finger lands a frame late.
        r.record(frame([1, 2, 3], y: [0.8, 0.8, 0.8]), now: t + 0.01)
        t += 0.01
        for step in 1...20 {
            t += 0.01
            let y = 0.8 - Double(step) * 0.02
            r.record(contacts([(1, 0.4, y), (2, 0.45, y), (3, 0.5, y), (4, 0.55, y + 0.02)]), now: t)
        }
        r.record(frame([], y: []), now: t + 0.01)
        flush()
        XCTAssertEqual(c.began, 0, "the island never opened")
        // Three fingers wandering for seconds: shown, then dropped, running nothing.
        for step in 0...400 {
            t += 0.01
            let y = 0.5 + 0.2 * sin(Double(step) / 10)
            r.record(frame([1, 2, 3], y: [y, y, y]), now: t)
        }
        r.record(frame([], y: []), now: t + 0.01)
        flush()
        XCTAssertTrue(c.strokes.isEmpty)
    }

    func testScrollingBesideARestingThumbIsNeverBlocked() {
        let (r, _) = recognizer()
        var blocked = false, everBlocked = false
        r.onThreeFingers = { down in blocked = down; if down { everBlocked = true } }
        r.onNotAStroke = { blocked = false }
        var t = 0.0
        func contacts(_ values: [(Int, Double, Double)]) -> TrackpadSensorFrame {
            TrackpadSensorFrame(deviceID: 1, timestamp: 0, contacts: values.map { TrackpadSensorContact(identifier: $0.0, x: $0.1, y: $0.2) })
        }
        // Two fingers scrolling while the thumb rests: scrolling is never blocked.
        for step in 0...30 {
            t += 0.01
            let y = 0.8 - Double(step) * 0.015
            r.record(contacts([(1, 0.45, y), (2, 0.5, y), (9, 0.2, 0.2)]), now: t)
        }
        XCTAssertFalse(everBlocked)
        r.record(frame([], y: []), now: t + 0.01)
        // Three fingers drawing: blocked while they draw.
        for step in 0...10 { t += 0.01; r.record(frame([1, 2, 3], y: Array(repeating: 0.8 - Double(step) * 0.02, count: 3)), now: t) }
        XCTAssertTrue(blocked)
        r.record(frame([], y: []), now: t + 0.01)
        XCTAssertFalse(blocked)
    }

    func testARestingThumbDoesNotStopTheStroke() {
        let (r, c) = recognizer()
        var t = 0.0
        func draw(_ y: Double, thumbY: Double) -> TrackpadSensorFrame {
            TrackpadSensorFrame(deviceID: 1, timestamp: 0, contacts: [
                TrackpadSensorContact(identifier: 1, x: 0.4, y: y), TrackpadSensorContact(identifier: 2, x: 0.45, y: y),
                TrackpadSensorContact(identifier: 3, x: 0.5, y: y), TrackpadSensorContact(identifier: 9, x: 0.2, y: thumbY),
            ])
        }
        // Three fingers draw down while the thumb rests, shifting a little.
        for step in 0...20 { t += 0.01; r.record(draw(0.8 - Double(step) * 0.02, thumbY: 0.2 + Double(step % 3) * 0.002), now: t) }
        r.record(frame([], y: []), now: t + 0.01)
        flush()
        XCTAssertEqual(c.strokes.count, 1)
    }

    func testAFingerStartingLateOnlyDelaysTheStroke() {
        let (r, c) = recognizer()
        var t = 0.0
        // The third finger stays put for the first moment, then all three draw down together.
        for step in 0...4 { t += 0.01; r.record(frame([1, 2, 3], y: [0.8 - Double(step) * 0.02, 0.8 - Double(step) * 0.02, 0.8]), now: t) }
        for step in 1...20 { t += 0.01; let y = 0.72 - Double(step) * 0.02; r.record(frame([1, 2, 3], y: [y, y, y + 0.08]), now: t) }
        r.record(frame([], y: []), now: t + 0.01)
        flush()
        XCTAssertEqual(c.strokes.count, 1)
    }

    func testStaggeredLiftAndFingerSwapEndTheStrokeWhereItWas() {
        let (r, c) = recognizer()
        var t = 0.0
        for step in 0...20 { t += 0.01; r.record(frame([1, 2, 3], y: Array(repeating: 0.8 - Double(step) * 0.02, count: 3)), now: t) }
        // One finger lifts; the other two keep moving for 200 ms before lifting: not part of it.
        for step in 0...20 { t += 0.01; r.record(frame([1, 2], y: [0.4 + Double(step) * 0.02, 0.4 + Double(step) * 0.02]), now: t) }
        r.record(frame([], y: []), now: t + 0.01)
        // A swap: the third finger is a different one when three land again.
        for step in 0...20 { t += 0.01; r.record(frame([4, 5, 6], y: Array(repeating: 0.8 - Double(step) * 0.02, count: 3)), now: t) }
        for step in 0...20 { t += 0.01; r.record(frame([4, 5, 9], y: Array(repeating: 0.4 + Double(step) * 0.02, count: 3)), now: t) }
        r.record(frame([], y: []), now: t + 0.01)
        flush()
        XCTAssertEqual(c.strokes.count, 2)
        for stroke in c.strokes {
            XCTAssertGreaterThan((stroke.last?.y ?? 0) - (stroke.first?.y ?? 0), 150, "only the downward three-finger part counts")
        }
    }

    func testOneTrackpadPerTouch() {
        let (r, c) = recognizer()
        var t = 0.0
        for step in 0...20 {
            t += 0.01
            r.record(frame([1, 2, 3], y: Array(repeating: 0.8 - Double(step) * 0.02, count: 3), device: 1), now: t)
            // A second trackpad's frames in between must not join or break the stroke.
            r.record(frame([7, 8, 9], y: [0.1, 0.9, 0.5], device: 2), now: t)
        }
        r.record(frame([], y: [], device: 1), now: t + 0.01)
        flush()
        XCTAssertEqual(c.strokes.count, 1)
    }

    func testAppGesturesWinAndAmbiguityNeverFallsThrough() {
        let down = DrawTemplate.down.pattern, loop = DrawTemplate.loop.pattern
        let all = [
            DrawGesture(pattern: down, action: .builtIn(.nextTab)),
            DrawGesture(pattern: loop, action: .builtIn(.close)),
            DrawGesture(pattern: loop, action: .builtIn(.quit), app: "com.example.editor"),
            DrawGesture(pattern: down, action: .nothing, app: "com.example.game"),
            DrawGesture(pattern: down, action: .builtIn(.minimize), app: "com.example.twin"),
            DrawGesture(pattern: down, action: .builtIn(.fullScreen), app: "com.example.twin"),
        ]
        XCTAssertEqual(DrawResolution.resolve(loop, gestures: all, app: "com.example.editor"), .run(all[2], .builtIn(.quit)))
        XCTAssertEqual(DrawResolution.resolve(loop, gestures: all, app: "com.example.other"), .run(all[1], .builtIn(.close)))
        XCTAssertEqual(DrawResolution.resolve(down, gestures: all, app: "com.example.game"), .doNothing(all[3]))
        // Two of the app's own gestures tie: neither runs, and All Apps' down is not used instead.
        XCTAssertEqual(DrawResolution.resolve(down, gestures: all, app: "com.example.twin"), .ambiguous)
    }

    func testScrollBlockerLetsAMouseWheelThroughAfterALift() throws {
        let blocker = DrawScrollBlocker()
        func scroll(phase: Int64, momentum: Int64) throws -> CGEvent {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 4, wheel2: 0, wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            return event
        }
        blocker.setThreeFingersDown(true)
        XCTAssertNil(blocker.handle(.scrollWheel, try scroll(phase: 2, momentum: 0)), "three-finger scroll is swallowed")
        blocker.setThreeFingersDown(false)
        XCTAssertNil(blocker.handle(.scrollWheel, try scroll(phase: 0, momentum: 2)), "its momentum after the lift too")
        // Events that pass come back unretained, as an event tap's do: keep them alive while checked.
        let wheel = try scroll(phase: 0, momentum: 0), later = try scroll(phase: 0, momentum: 2)
        withExtendedLifetime((wheel, later)) {
            XCTAssertTrue(blocker.handle(.scrollWheel, wheel)?.takeUnretainedValue() === wheel, "a mouse wheel passes")
            XCTAssertTrue(blocker.handle(.scrollWheel, later)?.takeUnretainedValue() === later, "nothing is swallowed after that")
        }
    }

    func testEarlierExceptionsBecomeAppGestures() {
        final class Storage: PluginStorage {
            var values: [String: Any] = [:]
            func object(forKey key: String) -> Any? { values[key] }
            func data(forKey key: String) -> Data? { values[key] as? Data }
            func string(forKey key: String) -> String? { values[key] as? String }
            func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
            func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
            func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
            func set(_ value: Any?, forKey key: String) { values[key] = value }
            func removeObject(forKey key: String) { values[key] = nil }
            func migrateValueIfNeeded(fromLegacyKey legacyKey: String, to key: String) {}
        }
        let storage = Storage()
        storage.set(Data("""
        [{"name":"Close","pattern":[[0,1]],"defaultAction":{"kind":"builtIn","builtIn":"close"},
          "overrides":{"com.apple.Safari":{"kind":"builtIn","builtIn":"quit"}}}]
        """.utf8), forKey: "gestures")
        let gestures = DrawGestureStore.gestures(storage)
        XCTAssertEqual(gestures.map(\.app), [nil, "com.apple.Safari"])
        XCTAssertEqual(gestures.map(\.action), [.builtIn(.close), .builtIn(.quit)])
    }
}
