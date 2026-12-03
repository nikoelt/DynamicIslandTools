import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import MacToolsPluginKit
import OSLog

/// Ties the three-finger stroke recognizer, the trail, the island and the user's shapes together.
@MainActor
final class DrawGesturesController: ObservableObject, DrawStrokeDelegate {
    @Published private(set) var gestures: [DrawGesture]
    enum RecordingTarget: Equatable { case existing(UUID), newGesture, addSample(UUID) }
    /// The next drawing is captured as a shape for this target instead of running anything.
    @Published private(set) var recording: RecordingTarget?
    /// The last shape drawn for a new gesture, shown in the New Gesture sheet.
    @Published private(set) var recordedPattern: GesturePattern?
    @Published private(set) var disabledApps: Set<String>
    @Published private(set) var starterOffered: Bool
    /// The last stroke's outcome, shown in Settings: a gesture's name, or nil for no match.
    @Published private(set) var lastMatch: String?
    @Published private(set) var lastStrokeAt: Date?
    @Published private(set) var enabled: Bool
    @Published private(set) var trailEnabled: Bool
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var conflicts: [PluginInputGestureConflict] = []
    /// macOS itself uses three fingers (three-finger drag, swipes or tap): drawing pauses.
    @Published private(set) var trackpadConflict = DrawTrackpadSettings.conflictingThreeFingerFeature

    var onStateChange: (() -> Void)?
    /// A gesture, app list or display choice changed: MacTools' backup should take a new copy.
    var onPreferencesChange: (() -> Void)?

    private let storage: any PluginStorage
    private let recognizer = DrawStrokeRecognizer()
    private let scrollBlocker = DrawScrollBlocker()
    private let trail = DrawStrokeTrail()
    private let compactFeedback = DrawGestureFeedback()
    private let stampFeedback = DrawExpandedFeedback(shape: .stamp)
    private let plateFeedback = DrawExpandedFeedback(shape: .plate)
    @Published private(set) var feedbackStyle: DrawFeedbackStyle
    /// The display this stroke uses: the chosen style, or the compact wings while a notification
    /// card or the hover panel already owns the space under the island.
    private var activeFeedback: DrawFeedbackPresenting?
    private var liveAction: DrawFeedbackAction?
    /// Names an action's symbol for the island; set by the plugin.
    var actionSymbol: (DrawAction) -> String = { _ in "scribble" }
    private var inputService: (any TrackpadInputService)?
    private var subscription: UUID?
    private var weighing = false
    private var active = false
    private var observers: [NSObjectProtocol] = []
    private var lastVisibleState = ""
    private let runner = DrawActionRunner()
    /// Points of the stroke so far, and the pattern size last matched.
    private var livePoints: [CGPoint] = []
    private var liveVectorCount = 0
    /// The trail draws the stroke from where the pointer is, at this share of trackpad size.
    private static let trailScale = 0.6
    private var trailOrigin: CGPoint = .zero
    private var strokeIgnored = false
    /// The app in front when the stroke began: the action goes there or nowhere.
    private var strokeApp: NSRunningApplication?
    /// Names an action; set by the plugin, which owns localisation.
    var actionTitle: (DrawAction) -> String = { _ in "" }
    var recordingTitle = "Recording"
    private let logger = Logger(subsystem: "MacTools.DrawGestures", category: "gesture")

    init(storage: any PluginStorage) {
        self.storage = storage
        gestures = DrawGestureStore.gestures(storage)
        enabled = DrawGestureStore.enabled(storage)
        trailEnabled = DrawGestureStore.trail(storage)
        disabledApps = DrawGestureStore.disabledApps(storage)
        starterOffered = DrawGestureStore.starterOffered(storage)
        feedbackStyle = DrawGestureStore.feedbackStyle(storage)
        // Force calibration belonged to the three-finger click, which is gone.
        storage.removeObject(forKey: "calibration")
    }

    var hostContext: TrackpadActionHostContext? {
        get { runner.hostContext }
        set { runner.hostContext = newValue }
    }

    var macToolsCatalog: [ActionSurfaceCatalogItem] { runner.hostContext?.catalog ?? [] }

    // MARK: Lifecycle

    func activate() {
        active = true
        recognizer.delegate = self
        let blocker = scrollBlocker
        recognizer.onThreeFingers = { blocker.setThreeFingersDown($0) }
        recognizer.onNotAStroke = { blocker.release() }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recognizer.reset() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateScrollBlocking() }
        })
        // Coming back to MacTools after changing Trackpad settings re-checks them.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTrackpadSettings() }
        })
        refreshTrackpadSettings()
        apply()
    }

    func deactivate() {
        active = false
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        apply()
    }

    func setInputService(_ service: any TrackpadInputService) {
        inputService = service
        weighing = service.gesturesArePaused
        apply()
    }

    func setWeighing(_ paused: Bool) {
        guard paused != weighing else { return }
        weighing = paused
        apply()
    }

    func setConflicts(_ value: [PluginInputGestureConflict]) {
        // The host hands these over on every rebuild; reporting a change for the same list would
        // start the next rebuild, and so on without end.
        guard value != conflicts else { return }
        conflicts = value
        apply()
    }

    func refreshTrust() {
        refreshTrackpadSettings()
        let now = AXIsProcessTrusted()
        guard now != trusted else { return }
        trusted = now
        apply()
    }

    func refreshTrackpadSettings() {
        let now = DrawTrackpadSettings.conflictingThreeFingerFeature
        guard now != trackpadConflict else { return }
        trackpadConflict = now
        apply()
    }

    /// Whether three-finger strokes are read at all: drawing or recording.
    private var wantsStrokes: Bool {
        active && trusted && conflicts.isEmpty && !trackpadConflict && !weighing && inputService != nil
            && (enabled || recording != nil)
    }

    private func apply() {
        if wantsStrokes {
            subscribeFrames()
            scrollBlocker.start()
        } else {
            unsubscribeFrames()
            scrollBlocker.stop()
            trail.end()
        }
        recognizer.enabled = wantsStrokes
        updateScrollBlocking()
        // Only what the host renders (status, switch, claim) asks it to rebuild; a rebuild that
        // calls back here must never start another one.
        let visible = "\(enabled)|\(trusted)|\(conflicts.map(\.ownerPluginID))|\(trackpadConflict)|\(wantsStrokes)"
        guard visible != lastVisibleState else { return }
        lastVisibleState = visible
        onStateChange?()
    }

    /// Three fingers scroll normally in apps where gestures are off.
    private func updateScrollBlocking() {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        scrollBlocker.allowed = recording != nil || front.map(disabledApps.contains) != true
    }

    private func subscribeFrames() {
        guard subscription == nil, let inputService else { return }
        let recognizer = recognizer
        subscription = inputService.subscribe(purpose: .gestures) { event in
            switch event {
            case let .frame(frame): recognizer.record(frame)
            case .interrupted: recognizer.reset()
            }
        }
    }

    private func unsubscribeFrames() {
        if let subscription { inputService?.unsubscribe(subscription) }
        subscription = nil
        recognizer.reset()
    }

    // MARK: Settings

    func setEnabled(_ value: Bool) {
        enabled = value
        DrawGestureStore.setEnabled(value, storage)
        apply()
    }

    func setTrailEnabled(_ value: Bool) {
        trailEnabled = value
        DrawGestureStore.setTrail(value, storage)
        onPreferencesChange?()
        onStateChange?()
    }

    func setFeedbackStyle(_ style: DrawFeedbackStyle) {
        feedbackStyle = style
        DrawGestureStore.setFeedbackStyle(style, storage)
        onPreferencesChange?()
        onStateChange?()
    }

    /// Plays a ∩ drawn in about a second through the chosen display, ending on New Tab or Window.
    func previewFeedback() {
        let feedback = chooseFeedback()
        let points = (0...36).map { i -> CGPoint in
            let angle = Double.pi + Double.pi * Double(i) / 36
            return CGPoint(x: 100 + 100 * cos(angle), y: 100 + 100 * sin(angle))
        }
        let action = DrawFeedbackAction(symbol: DrawBuiltInAction.newTabOrWindow.systemImage,
                                        title: actionTitle(.builtIn(.newTabOrWindow)))
        feedback.begin()
        for step in 1...points.count {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 + Double(step) * 0.025) {
                feedback.update(points: Array(points.prefix(step)), action: step > 12 ? action : nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 + Double(points.count) * 0.025 + 0.2) {
            feedback.end()
        }
    }

    private func chooseFeedback() -> DrawFeedbackPresenting {
        switch feedbackStyle {
        case .compact: return compactFeedback
        case .stamp: return islandBusy ? compactFeedback : stampFeedback
        case .plate: return islandBusy ? compactFeedback : plateFeedback
        }
    }

    /// A notification card (level +2) or the hover panel is open under the island.
    private var islandBusy: Bool {
        guard let anchor = DrawIslandGeometry.notchAnchor() else { return false }
        let area = anchor.insetBy(dx: -200, dy: -260)
        return NSApp.windows.contains { window in
            window.isVisible && window is NSPanel && window.frame.intersects(area) && window.frame.height > 64
                && (window.level.rawValue == NSWindow.Level.statusBar.rawValue + 2
                    || (window.level == .statusBar && window.frame.width >= 260))
        }
    }

    // MARK: Gestures

    func addGesture(pattern: GesturePattern, action: DrawAction, app: String?) {
        gestures.append(DrawGesture(pattern: pattern, action: action, app: app))
        recordedPattern = nil
        saveGestures()
    }

    func removeGesture(_ id: UUID) {
        gestures.removeAll { $0.id == id }
        if recording == .existing(id) { record(nil) }
        saveGestures()
    }

    func rename(_ id: UUID, to name: String) {
        update(id) { $0.name = name }
    }

    /// A new shape replaces every sample: they were drawings of the old one.
    func setPattern(_ id: UUID, _ pattern: GesturePattern) {
        update(id) { $0.pattern = pattern; $0.variants = [] }
    }

    func clearExtraSamples(_ id: UUID) {
        update(id) { $0.variants = [] }
    }

    func setAction(_ id: UUID, _ action: DrawAction?) {
        update(id) { $0.action = action }
    }

    /// nil moves the gesture to All Apps.
    func setApp(_ id: UUID, _ bundleID: String?) {
        update(id) {
            $0.app = bundleID
            // "Do Nothing" only makes sense where it replaces an All Apps gesture.
            if bundleID == nil, $0.action == .nothing { $0.action = nil }
        }
    }

    /// Apps with gestures of their own, by name.
    var appsWithGestures: [String] {
        Array(Set(gestures.compactMap(\.app))).sorted { DrawAppInfo.name($0) < DrawAppInfo.name($1) }
    }

    func setDisabled(_ disabled: Bool, app bundleID: String) {
        if disabled { disabledApps.insert(bundleID) } else { disabledApps.remove(bundleID) }
        DrawGestureStore.setDisabledApps(disabledApps, storage)
        updateScrollBlocking()
        onPreferencesChange?()
        onStateChange?()
    }

    /// The user's Zen/Gesturefy set, offered once; skipped shapes already present stay single.
    func addStarterGestures() {
        for (template, action) in DrawTemplate.starters
            where !gestures.contains(where: { $0.app == nil && $0.action == .builtIn(action) }) {
            gestures.append(DrawGesture(pattern: template.pattern, action: .builtIn(action)))
        }
        dismissStarterOffer()
        saveGestures()
    }

    func dismissStarterOffer() {
        starterOffered = true
        DrawGestureStore.setStarterOffered(storage)
    }

    /// Captures the next drawing for a gesture (or a new one) instead of running anything.
    func record(_ target: RecordingTarget?) {
        recording = target
        if target == .newGesture { recordedPattern = nil }
        apply()
    }

    func clearRecordedPattern() { recordedPattern = nil }

    /// Another gesture whose shape is close enough to be confused with this one (Gesturefy warns
    /// at 0.1). It warns; it never blocks.
    func similarGesture(to pattern: GesturePattern, app: String?, excluding id: UUID? = nil) -> DrawGesture? {
        closest(to: pattern, among: gestures.filter { $0.id != id && $0.app == app })
    }

    /// For an app gesture: the All Apps gesture it replaces in that app, if the shapes match.
    func replacedGesture(for pattern: GesturePattern, app: String?) -> DrawGesture? {
        guard app != nil else { return nil }
        return closest(to: pattern, among: gestures.filter { $0.app == nil })
    }

    private func closest(to pattern: GesturePattern, among candidates: [DrawGesture]) -> DrawGesture? {
        candidates.filter { !$0.pattern.isEmpty }.min { a, b in
            similarity(pattern, a.pattern) < similarity(pattern, b.pattern)
        }.flatMap { similarity(pattern, $0.pattern) < 0.1 ? $0 : nil }
    }

    private func similarity(_ a: GesturePattern, _ b: GesturePattern) -> Double {
        GesturefyMatcher.similarityByDTW(a, b) + GesturefyMatcher.similarityByProportion(a, b)
    }

    func title(of gesture: DrawGesture) -> String {
        if !gesture.name.isEmpty { return gesture.name }
        return gesture.action.map(actionTitle) ?? ""
    }

    private func update(_ id: UUID, _ change: (inout DrawGesture) -> Void) {
        guard let index = gestures.firstIndex(where: { $0.id == id }) else { return }
        change(&gestures[index])
        saveGestures()
    }

    private func saveGestures() {
        DrawGestureStore.setGestures(gestures, storage)
        onPreferencesChange?()
        onStateChange?()
    }

    // MARK: Backup

    var backup: DrawGesturesBackup {
        DrawGesturesBackup(gestures: gestures, disabledApps: disabledApps.sorted(),
                           feedbackStyle: feedbackStyle.rawValue, trail: trailEnabled)
    }

    /// Replaces everything with a checked backup. Returns false, changing nothing, when invalid.
    @discardableResult
    func restore(_ data: Data) -> Bool {
        guard let backup = DrawGesturesBackup.decodeValidated(data) else { return false }
        gestures = backup.gestures
        disabledApps = Set(backup.disabledApps)
        feedbackStyle = DrawFeedbackStyle(rawValue: backup.feedbackStyle) ?? .stamp
        trailEnabled = backup.trail
        DrawGestureStore.setGestures(gestures, storage)
        DrawGestureStore.setDisabledApps(disabledApps, storage)
        DrawGestureStore.setFeedbackStyle(feedbackStyle, storage)
        DrawGestureStore.setTrail(trailEnabled, storage)
        dismissStarterOffer()
        updateScrollBlocking()
        onPreferencesChange?()
        onStateChange?()
        return true
    }

    /// Adds Gesturefy's gestures to All Apps; returns how many came across and which were left out.
    func importGesturefy(_ data: Data) -> GesturefyImport.Result? {
        guard let result = GesturefyImport.parse(data) else { return nil }
        let room = max(0, DrawGesturesBackup.maximumGestures - gestures.count)
        gestures.append(contentsOf: result.gestures.prefix(room))
        dismissStarterOffer()
        saveGestures()
        return result
    }

    /// What each stroke drew and how close every gesture came, for `log stream --level debug
    /// --predicate 'subsystem == "MacTools.DrawGestures"'` when recognition misbehaves.
    private func logStroke(points: [CGPoint], pattern: GesturePattern, resolution: DrawResolution) {
        let length = zip(points, points.dropFirst()).reduce(0.0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        let shape = pattern.map { "(\(Int($0[0])),\(Int($0[1])))" }.joined()
        let scores = gestures.map { gesture -> String in
            let best = gesture.samples.map { GesturefyMatcher.similarityByDTW(pattern, $0) }.min() ?? 1
            return "\(title(of: gesture))=\(String(format: "%.3f", best))"
        }.joined(separator: " ")
        let outcome: String
        switch resolution {
        case .none: outcome = "none"
        case .ambiguous: outcome = "ambiguous"
        case let .doNothing(gesture): outcome = "doNothing \(title(of: gesture))"
        case let .run(gesture, _): outcome = "run \(title(of: gesture))"
        }
        logger.debug("stroke points=\(points.count) length=\(Int(length)) vectors=\(shape, privacy: .public) dtw[\(scores, privacy: .public)] -> \(outcome, privacy: .public)")
    }

    private func resolve(_ pattern: GesturePattern) -> DrawResolution {
        DrawResolution.resolve(pattern, gestures: gestures, app: strokeApp?.bundleIdentifier)
    }

    // MARK: DrawStrokeDelegate

    func strokeBegan(at point: CGPoint) {
        // Turned three-finger drag back on since the last check: macOS owns three fingers again.
        refreshTrackpadSettings()
        strokeApp = NSWorkspace.shared.frontmostApplication
        // Gestures are off in this app: the stroke is ignored, so it never shows or runs.
        let front = strokeApp?.bundleIdentifier
        strokeIgnored = trackpadConflict || (recording == nil && front.map(disabledApps.contains) == true)
        guard !strokeIgnored else { return }
        livePoints = [point]
        liveVectorCount = 0
        liveAction = recording == nil ? nil : DrawFeedbackAction(symbol: "record.circle", title: recordingTitle)
        let mouse = NSEvent.mouseLocation
        trailOrigin = CGPoint(x: mouse.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - mouse.y)
        if trailEnabled { trail.begin(at: trailPoint(point)) }
        activeFeedback = chooseFeedback()
        activeFeedback?.begin()
        activeFeedback?.update(points: livePoints, action: liveAction)
    }

    func strokeMoved(to point: CGPoint) {
        guard !strokeIgnored, !livePoints.isEmpty else { return }
        livePoints.append(point)
        if trailEnabled { trail.add(trailPoint(point)) }
        defer { activeFeedback?.update(points: livePoints, action: liveAction) }
        guard recording == nil else { return }
        // Re-matched only when the shape gains a segment.
        var constructor = PatternConstructor()
        for point in livePoints { constructor.addPoint(x: point.x, y: point.y) }
        let pattern = constructor.pattern
        guard pattern.count != liveVectorCount else { return }
        liveVectorCount = pattern.count
        if case let .run(_, action) = resolve(pattern) {
            liveAction = DrawFeedbackAction(symbol: actionSymbol(action), title: actionTitle(action))
        } else {
            liveAction = nil
        }
    }

    private func trailPoint(_ point: CGPoint) -> CGPoint {
        guard let first = livePoints.first else { return trailOrigin }
        return CGPoint(x: trailOrigin.x + (point.x - first.x) * Self.trailScale,
                       y: trailOrigin.y + (point.y - first.y) * Self.trailScale)
    }

    func strokeEnded(points: [CGPoint]) {
        trail.end()
        livePoints = []
        guard !strokeIgnored else { strokeIgnored = false; return }
        // Fold the island back as the fingers lift, whatever happens next.
        activeFeedback?.end()
        guard !points.isEmpty else { return }
        var constructor = PatternConstructor()
        for point in points { constructor.addPoint(x: point.x, y: point.y) }
        let pattern = constructor.pattern
        lastStrokeAt = Date()
        switch recording {
        case let .existing(id):
            update(id) { $0.pattern = pattern; $0.variants = [] }
            record(nil)
            return
        case let .addSample(id):
            update(id) { gesture in
                gesture.variants.append(pattern)
                if gesture.samples.count > DrawGesture.maximumSamples { gesture.variants.removeFirst() }
            }
            record(nil)
            return
        case .newGesture:
            recordedPattern = pattern
            record(nil)
            return
        case nil:
            break
        }
        // Switched apps mid-stroke: the action was meant for the other one.
        guard let app = strokeApp, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return }
        let resolution = resolve(pattern)
        logStroke(points: points, pattern: pattern, resolution: resolution)
        switch resolution {
        case .none, .ambiguous:
            lastMatch = nil
        case let .doNothing(gesture):
            // Matched on purpose, turned off in this app: no shake.
            lastMatch = title(of: gesture)
        case let .run(gesture, action):
            lastMatch = title(of: gesture)
            // A shortcut that is gone or an app that left: the system's own "couldn't" sound.
            runner.run(action, in: app) { outcome in
                if outcome == .failed { NSSound.beep() }
            }
        }
    }
}
