import AppKit
import MacToolsPluginKit
import OSLog

/// Reports from the stroke recognizer, delivered on the main thread. Points are in a virtual
/// y-down space about 1000 wide, scaled from the trackpad, as Gesturefy's patterns expect.
@MainActor
protocol DrawStrokeDelegate: AnyObject {
    func strokeBegan(at point: CGPoint)
    func strokeMoved(to point: CGPoint)
    /// Empty when the stroke was cancelled (a fourth finger, the trackpad paused).
    func strokeEnded(points: [CGPoint])
}

/// Draws with three fingers on the trackpad, no click: macOS does nothing with three fingers once
/// three-finger drag, swipes and tap are off, so they belong to the gesture. The stroke is the
/// three fingers' centre, read from the trackpad's frames. Nothing is intercepted, held back or
/// replayed; with no finger on the trackpad no frame arrives and nothing runs.
///
/// Rules that keep ordinary use out:
/// - the three fingers move together: the slowest goes at least half as far as the fastest, all
///   the centre's way. Two fingers scrolling beside a resting thumb, or one finger moving the
///   pointer, never draw. Fingers that don't yet move together are watched again from where they
///   are, so a finger starting a moment late only delays the start;
/// - the start is brisk: the centre covers `startDistance` within `startWindow`, so a resting
///   hand drifting never draws;
/// - with a thumb or palm also on the trackpad, the three that move draw and the rest must stay
///   still. Whenever a contact lands or lifts, every contact is measured afresh from there, and
///   once drawing the three fingers are fixed. A fourth contact moving with them is a
///   four-finger swipe, which cancels the touch;
/// - the island and trail appear as the stroke starts. Only with a thumb or palm also down do they
///   wait until the stroke is `revealLength` long: a four-finger swipe whose fourth finger looks
///   still for a frame is cancelled before then and shows nothing. A stroke shorter than
///   `minimumLength` runs nothing;
/// - a stroke still going after `maximumDuration` is a hand wandering, not a gesture: it is
///   dropped and the rest of the touch ignored;
/// - a finger lifting for a moment (3 → 2 → 3) is forgiven for `liftGrace`; after that the stroke
///   stops taking points and ends when the last finger lifts, never on two fingers;
/// - a different finger landing (a swap) ends the stroke where it was, rather than jumping;
/// - one trackpad per touch: frames from another trackpad are ignored until this one is empty.
final class DrawStrokeRecognizer: @unchecked Sendable {
    static let width = 1000.0
    static let height = 650.0
    static let startDistance = 18.0
    static let startWindow: TimeInterval = 0.15
    /// With an extra contact down: by this length a four-finger swipe has always been cancelled.
    static let revealLength = 40.0
    static let minimumLength = 90.0
    static let liftGrace: TimeInterval = 0.06
    /// Gestures take 0.1–1 s; nothing deliberate takes this long.
    static let maximumDuration: TimeInterval = 2.5
    /// The fingers' last moments before lifting often hook; they are dropped.
    static let tailTrim: TimeInterval = 0.03
    /// The slowest finger moves at least this share of the fastest, each within this angle of the centre.
    static let fingerShare = 0.5
    static let coherentCosine = 0.7
    /// A contact beyond the three that has moved less than this, or less than half as far as the
    /// slowest drawing finger, is resting (a thumb, the edge of a palm).
    static let restSlack = 6.0
    static let restShare = 0.5
    /// Scrolling is blocked once each of the three fingers has moved this far together; a resting
    /// thumb never does, so two-finger scrolling beside it is never touched.
    static let blockMove = 3.0

    weak var delegate: DrawStrokeDelegate?
    private let logger = Logger(subsystem: "MacTools.DrawGestures", category: "stroke")
    /// Told, on the frame thread, while exactly three fingers rest on the trackpad.
    var onThreeFingers: ((Bool) -> Void)?
    /// Told when a blocked touch turns out not to be a stroke (two fingers scrolling beside a
    /// resting thumb): scrolling must flow again at once, its swallowing dropped.
    var onNotAStroke: (() -> Void)?
    private var threeFingersReported = false

    private let lock = NSLock()
    private var enabledValue = false

    // Confined to the frame thread, guarded by `lock` for enable/reset.
    private var device: UInt64?
    private var cancelledTouch = false
    /// Every contact's position when the set of contacts last changed; movement counts from here.
    private var baseline: [Int: CGPoint] = [:]
    /// The three fingers drawing, fixed once the stroke starts.
    private var locked: Set<Int>?
    private var origin: CGPoint?
    private var originTime: TimeInterval = 0
    private var startContacts: [Int: CGPoint] = [:]
    private var points: [CGPoint] = []
    private var times: [TimeInterval] = []
    private var length = 0.0
    private var drawing = false
    /// The delegate has been told: the island and trail are showing.
    private var revealed = false
    /// A contact beyond the three was down at some point during the stroke.
    private var extrasSeen = false
    /// The stroke stopped taking points; it ends when the last finger lifts.
    private var lifting = false
    private var belowThreeSince: TimeInterval?
    // For the debug log.
    private var touchStart: TimeInterval?
    private var mostContacts = 0
    private var restarts = 0
    private var strokeStart: TimeInterval = 0

    var enabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return enabledValue }
        set { lock.lock(); enabledValue = newValue; if !newValue { resetLocked() }; lock.unlock() }
    }

    func reset() {
        lock.lock(); resetLocked(); lock.unlock()
    }

    func record(_ frame: TrackpadSensorFrame, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        defer { lock.unlock() }
        guard enabledValue else { return }
        if let device, frame.deviceID != device { return }
        if frame.contacts.isEmpty {
            // Every finger off this trackpad: a stroke in progress ends with what it has.
            reportThreeFingers(false)
            finishLocked()
            endTouchLocked()
            return
        }
        device = frame.deviceID
        mostContacts = max(mostContacts, frame.contacts.count)
        guard !cancelledTouch else { return }
        let fingers: [TrackpadSensorContact]
        switch drawingFingers(frame.contacts) {
        case let .fingers(chosen): fingers = chosen
        case let .cancel(reason):
            // A fourth finger moving (Mission Control, Spaces): nothing for the rest of the touch.
            if drawing || origin != nil { logger.debug("cancelled: \(reason, privacy: .public)") }
            cancelLocked()
            cancelledTouch = true
            reportThreeFingers(false)
            return
        }
        guard fingers.count == 3 else {
            if origin != nil {
                if belowThreeSince == nil { belowThreeSince = now }
                if let since = belowThreeSince, now - since > Self.liftGrace {
                    if drawing { lifting = true } else { clearStrokeLocked(); releaseScroll() }
                }
            }
            return
        }
        guard !lifting else { return }
        belowThreeSince = nil
        if touchStart == nil { touchStart = now }
        let centre = CGPoint(x: fingers.map(\.x).reduce(0, +) / 3 * Self.width,
                             y: (1 - fingers.map(\.y).reduce(0, +) / 3) * Self.height)
        let contacts = Dictionary(fingers.map { ($0.identifier, Self.point($0)) }, uniquingKeysWith: { first, _ in first })
        guard let origin else {
            anchor(at: centre, contacts: contacts, now: now)
            return
        }
        if drawing || allMoving(contacts) { reportThreeFingers(true) }
        if Set(contacts.keys) != Set(startContacts.keys) {
            // A different finger landed: end the stroke where it was instead of jumping.
            if drawing { lifting = true } else { anchor(at: centre, contacts: contacts, now: now) }
            return
        }
        if !drawing {
            let moved = CGPoint(x: centre.x - origin.x, y: centre.y - origin.y)
            let distance = hypot(moved.x, moved.y)
            guard distance >= Self.startDistance else {
                // Too slow to be a stroke: a hand settling or drifting. Watch again from here.
                if now - originTime > Self.startWindow {
                    anchor(at: centre, contacts: contacts, now: now)
                    releaseScroll()
                }
                return
            }
            if let reason = incoherence(contacts, centreMove: moved, distance: distance) {
                restarts += 1
                logger.debug("not a stroke yet (\(reason, privacy: .public)); watching again from here")
                anchor(at: centre, contacts: contacts, now: now)
                releaseScroll()
                return
            }
            logStart(contacts: contacts, fingers: fingers, extras: frame.contacts.count - 3, distance: distance, now: now)
            strokeStart = now
            drawing = true
            locked = Set(contacts.keys)
            extrasSeen = frame.contacts.count > 3
            points = [origin, centre]
            times = [now, now]
            length = distance
            revealIfLongEnough()
            return
        }
        if now - strokeStart > Self.maximumDuration {
            logger.debug("cancelled: still drawing after \(Self.maximumDuration)s, length \(Int(self.length))")
            cancelLocked()
            cancelledTouch = true
            reportThreeFingers(false)
            return
        }
        if frame.contacts.count > 3 { extrasSeen = true }
        if let last = points.last { length += hypot(centre.x - last.x, centre.y - last.y) }
        points.append(centre)
        times.append(now)
        if revealed { report { $0.strokeMoved(to: centre) } } else { revealIfLongEnough() }
    }

    private func anchor(at centre: CGPoint, contacts: [Int: CGPoint], now: TimeInterval) {
        origin = centre
        originTime = now
        startContacts = contacts
    }

    /// Tells the delegate once the stroke is long enough to be meant, with every point so far.
    private func revealIfLongEnough() {
        guard !revealed, !extrasSeen || length >= Self.revealLength, let first = points.first else { return }
        revealed = true
        let rest = Array(points.dropFirst())
        report { delegate in
            delegate.strokeBegan(at: first)
            for point in rest { delegate.strokeMoved(to: point) }
        }
    }

    private enum Selection {
        case fingers([TrackpadSensorContact])
        case cancel(String)
    }

    /// The three contacts that draw. With more on the trackpad: the three fixed when the stroke
    /// started, or before that the three that moved furthest, and every other one must rest.
    private func drawingFingers(_ all: [TrackpadSensorContact]) -> Selection {
        let ids = Set(all.map(\.identifier))
        if ids != Set(baseline.keys) {
            // A contact landed or lifted: measure everyone from here, so a late finger or a churned
            // id is judged on what it does next, not on a stale starting point.
            baseline = Dictionary(all.map { ($0.identifier, Self.point($0)) }, uniquingKeysWith: { first, _ in first })
        }
        if let locked {
            let drawers = all.filter { locked.contains($0.identifier) }
            guard drawers.count == 3 else { return .fingers(drawers) }
            let extras = all.filter { !locked.contains($0.identifier) }
            guard extras.count <= 2 else { return .cancel("\(all.count) contacts") }
            if let reason = movingExtra(drawers: drawers, extras: extras) { return .cancel(reason) }
            return .fingers(drawers)
        }
        guard all.count > 3 else { return .fingers(all) }
        guard all.count <= 5 else { return .cancel("\(all.count) contacts") }
        let ranked = all.sorted { moved($0) > moved($1) }
        let drawers = Array(ranked.prefix(3)), extras = Array(ranked.dropFirst(3))
        if let reason = movingExtra(drawers: drawers, extras: extras) { return .cancel(reason) }
        return .fingers(drawers)
    }

    private func moved(_ contact: TrackpadSensorContact) -> Double {
        guard let start = baseline[contact.identifier] else { return 0 }
        let now = Self.point(contact)
        return hypot(now.x - start.x, now.y - start.y)
    }

    /// A contact beyond the three moving along with them: a four-finger swipe, not a resting thumb.
    private func movingExtra(drawers: [TrackpadSensorContact], extras: [TrackpadSensorContact]) -> String? {
        guard let slowest = drawers.map(moved).min(), let extra = extras.map(moved).max() else { return nil }
        guard extra >= Self.restSlack, extra >= slowest * Self.restShare else { return nil }
        return "\(drawers.count + extras.count) fingers moving (drawers ≥\(Int(slowest)), extra \(Int(extra)))"
    }

    private static func point(_ contact: TrackpadSensorContact) -> CGPoint {
        CGPoint(x: contact.x * width, y: (1 - contact.y) * height)
    }

    /// Why the three fingers are not moving as one hand, or nil when they are.
    private func incoherence(_ contacts: [Int: CGPoint], centreMove: CGPoint, distance: Double) -> String? {
        var lengths: [Double] = []
        for (id, now) in contacts {
            guard let start = startContacts[id] else { return "finger changed" }
            let move = CGPoint(x: now.x - start.x, y: now.y - start.y)
            let length = hypot(move.x, move.y)
            guard length > 0 else { return "a finger still" }
            let cosine = (move.x * centreMove.x + move.y * centreMove.y) / (length * distance)
            guard cosine >= Self.coherentCosine else { return "a finger off course, cos \(String(format: "%.2f", cosine))" }
            lengths.append(length)
        }
        let slowest = lengths.min() ?? 0, fastest = lengths.max() ?? 1
        guard slowest >= fastest * Self.fingerShare else {
            return "a finger lagging, \(Int(slowest)) of \(Int(fastest))"
        }
        return nil
    }

    private func logStart(contacts: [Int: CGPoint], fingers: [TrackpadSensorContact], extras: Int, distance: Double, now: TimeInterval) {
        let moves = contacts.map { id, point -> Double in
            let start = startContacts[id] ?? point
            return hypot(point.x - start.x, point.y - start.y)
        }
        let ratio = (moves.min() ?? 0) / max(moves.max() ?? 1, 1)
        let xs = contacts.values.map(\.x), ys = contacts.values.map(\.y)
        let spread = hypot((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0))
        let pressures = fingers.map { String(Int($0.pressure)) }.joined(separator: ",")
        let sinceLanding = Int((now - (touchStart ?? now)) * 1000)
        logger.debug("stroke began: \(sinceLanding)ms after three fingers, \(self.restarts) restarts, centre \(Int(distance)) in \(Int((now - self.originTime) * 1000))ms, finger ratio \(String(format: "%.2f", ratio)), spread \(Int(spread)), pressure [\(pressures, privacy: .public)], resting extras \(extras), front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-", privacy: .public)")
    }

    /// Each of the three fingers moved since the anchor: a hand moving as one, as drawing does.
    private func allMoving(_ contacts: [Int: CGPoint]) -> Bool {
        contacts.allSatisfy { id, point in
            guard let start = startContacts[id] else { return false }
            return hypot(point.x - start.x, point.y - start.y) >= Self.blockMove
        }
    }

    /// Not a stroke after all: hand scrolling back, momentum included.
    private func releaseScroll() {
        guard threeFingersReported, !drawing else { return }
        threeFingersReported = false
        onNotAStroke?()
    }

    /// Once blocked, scrolling stays blocked until every finger lifts, so a finger lifting a
    /// moment early cannot let a two-finger scroll through mid-stroke.
    private func reportThreeFingers(_ down: Bool) {
        guard down != threeFingersReported else { return }
        threeFingersReported = down
        onThreeFingers?(down)
    }

    private func finishLocked() {
        guard drawing else { clearStrokeLocked(); return }
        var stroke = points
        if let last = times.last {
            var trimmed = stroke.count
            while trimmed > 3, let time = times[safe: trimmed - 1], last - time < Self.tailTrim { trimmed -= 1 }
            if trimmed < stroke.count { stroke = Array(stroke.prefix(trimmed + 1)) }
        }
        let result = length >= Self.minimumLength ? stroke : []
        let duration = Int(((times.last ?? strokeStart) - strokeStart) * 1000)
        logger.debug("stroke ended: length=\(Int(self.length)) over \(duration)ms, most contacts \(self.mostContacts)\(self.revealed ? "" : " (never shown)", privacy: .public)\(result.isEmpty ? " (too short, nothing runs)" : "", privacy: .public)")
        if revealed { report { $0.strokeEnded(points: result) } }
        clearStrokeLocked()
    }

    private func cancelLocked() {
        if revealed { report { $0.strokeEnded(points: []) } }
        clearStrokeLocked()
    }

    private func resetLocked() {
        cancelLocked()
        reportThreeFingers(false)
        endTouchLocked()
    }

    private func endTouchLocked() {
        baseline = [:]
        cancelledTouch = false
        device = nil
        touchStart = nil
        mostContacts = 0
        restarts = 0
    }

    private func clearStrokeLocked() {
        origin = nil
        startContacts = [:]
        points = []
        times = []
        length = 0
        drawing = false
        revealed = false
        extrasSeen = false
        locked = nil
        lifting = false
        belowThreeSince = nil
    }

    private func report(_ body: @escaping @MainActor (DrawStrokeDelegate) -> Void) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let delegate = self?.delegate else { return }
                body(delegate)
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Whether macOS uses three fingers itself. Draw Gestures only draws when it doesn't.
enum DrawTrackpadSettings {
    static var conflictingThreeFingerFeature: Bool {
        let keys = ["TrackpadThreeFingerDrag", "TrackpadThreeFingerHorizSwipeGesture",
                    "TrackpadThreeFingerVertSwipeGesture", "TrackpadThreeFingerTapGesture"]
        for domain in ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"] {
            CFPreferencesAppSynchronize(domain as CFString)
            for key in keys {
                if let value = CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? Int, value != 0 { return true }
            }
        }
        // Accessibility's three-finger drag lives here on newer macOS.
        if let value = CFPreferencesCopyAppValue("TrackpadThreeFingerDrag" as CFString, "com.apple.universalaccess" as CFString) as? Int,
           value != 0 { return true }
        return false
    }
}
