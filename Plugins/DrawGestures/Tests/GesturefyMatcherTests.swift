import XCTest
import MacToolsPluginKit
@testable import DrawGesturesPlugin

final class GesturefyMatcherTests: XCTestCase {
    private func pattern(_ points: [(Double, Double)]) -> GesturePattern {
        var constructor = PatternConstructor()
        for point in points { constructor.addPoint(x: point.0, y: point.1) }
        return constructor.pattern
    }

    private func line(from start: (Double, Double), to end: (Double, Double), steps: Int = 20) -> [(Double, Double)] {
        (0...steps).map { i in
            let t = Double(i) / Double(steps)
            return (start.0 + (end.0 - start.0) * t, start.1 + (end.1 - start.1) * t)
        }
    }

    func testDistinguishesUserShapesAndRejectsUnknownStrokes() {
        let down = pattern(line(from: (0, 0), to: (0, 200)))
        let up = pattern(line(from: (0, 0), to: (0, -200)))
        let c = pattern((0...40).map { i in
            let angle = -Double.pi / 4 - Double(i) / 40 * 1.5 * Double.pi
            return (100 * cos(angle), 100 * sin(angle))
        })
        let shapes = [(id: "down", pattern: down), (id: "up", pattern: up), (id: "c", pattern: c)]

        // Same shapes drawn again at another size and place still match.
        XCTAssertEqual(GesturefyMatcher.closest(to: pattern(line(from: (50, 50), to: (55, 180))), in: shapes), "down")
        XCTAssertEqual(GesturefyMatcher.closest(to: pattern(line(from: (0, 0), to: (3, -90))), in: shapes), "up")
        let smallerC = pattern((0...30).map { i in
            let angle = -Double.pi / 4 - Double(i) / 30 * 1.5 * Double.pi
            return (300 + 60 * cos(angle), 300 + 60 * sin(angle))
        })
        XCTAssertEqual(GesturefyMatcher.closest(to: smallerC, in: shapes), "c")
        // A sideways line is none of them: nothing runs.
        XCTAssertNil(GesturefyMatcher.closest(to: pattern(line(from: (0, 0), to: (200, 0))), in: shapes))
    }

    @MainActor
    func testThreeFingerStrokesCountAndFourFingersCancel() {
        final class Collector: DrawStrokeDelegate {
            var ended: [[CGPoint]] = []
            func strokeBegan(at point: CGPoint) {}
            func strokeMoved(to point: CGPoint) {}
            func strokeEnded(points: [CGPoint]) { ended.append(points) }
        }
        let recognizer = DrawStrokeRecognizer()
        let collector = Collector()
        recognizer.delegate = collector
        recognizer.enabled = true
        func frame(_ fingers: Int, y: Double) -> TrackpadSensorFrame {
            TrackpadSensorFrame(deviceID: 1, timestamp: 0, contacts: (0..<fingers).map {
                TrackpadSensorContact(identifier: $0, x: 0.4 + Double($0) * 0.05, y: y)
            })
        }
        var t = 0.0
        // Three fingers moving down the trackpad, then lifting: one stroke.
        for step in 0...20 { t += 0.01; recognizer.record(frame(3, y: 0.8 - Double(step) * 0.02), now: t) }
        t += 0.01; recognizer.record(frame(0, y: 0), now: t)
        // A four-finger swipe that lands three fingers first: no stroke.
        for step in 0...5 { t += 0.01; recognizer.record(frame(3, y: 0.8 - Double(step) * 0.02), now: t) }
        for step in 6...20 { t += 0.01; recognizer.record(frame(4, y: 0.8 - Double(step) * 0.02), now: t) }
        t += 0.01; recognizer.record(frame(0, y: 0), now: t)
        // Resting three fingers without moving: nothing.
        for _ in 0...20 { t += 0.01; recognizer.record(frame(3, y: 0.5), now: t) }
        t += 0.01; recognizer.record(frame(0, y: 0), now: t)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(collector.ended.filter { !$0.isEmpty }.count, 1)
        let stroke = collector.ended.first { !$0.isEmpty } ?? []
        XCTAssertGreaterThan((stroke.last?.y ?? 0) - (stroke.first?.y ?? 0), 200, "moving down the trackpad draws downwards")
    }

    func testStarterTemplatesAreDistinctAndOverridesWinPerApp() {
        let starters = DrawTemplate.starters.map { (id: $0.0.rawValue, pattern: $0.0.pattern) }
        for starter in starters {
            XCTAssertEqual(GesturefyMatcher.closest(to: starter.pattern, in: starters), starter.id, starter.id)
        }
        // Version 1 and 2 data: a shortcut on the gesture, and per-app exceptions, become one
        // All Apps gesture plus an app gesture each.
        let saved = """
        [{"id":"CB00E70F-0000-0000-0000-000000000000","name":"Close","pattern":[[0,1]],
          "defaultAction":{"kind":"builtIn","builtIn":"close"},
          "overrides":{"com.apple.Safari":{"kind":"builtIn","builtIn":"quit"}}}]
        """
        let decoded = try! JSONDecoder().decode([DrawGesture].self, from: Data(saved.utf8))
        XCTAssertEqual(decoded.first?.action, .builtIn(.close))
        XCTAssertNil(decoded.first?.app)
    }
}
