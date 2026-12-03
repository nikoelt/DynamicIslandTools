import CoreGraphics
import Foundation
import MacToolsPluginKit
import OSLog

/// With three-finger drag and swipes off, macOS scrolls with three fingers as with two. While
/// exactly three fingers rest on the trackpad, their scrolling is swallowed, with the momentum
/// that coasts on after they lift, so drawing never scrolls the page. Two-finger scrolling is
/// never touched.
///
/// The tap lives on its own thread and is switched off whenever three fingers are not down, so
/// ordinary scrolling never passes through it.
final class DrawScrollBlocker: @unchecked Sendable {
    /// How long momentum may keep arriving after the fingers lift.
    static let momentumGrace: TimeInterval = 1.2

    private let lock = NSLock()
    private var tap: CFMachPort?
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var threeFingersDown = false
    /// A scroll that began with three fingers: swallowed through its momentum.
    private var swallowingUntil: TimeInterval = 0
    private var allowedValue = true
    private let logger = Logger(subsystem: "MacTools.DrawGestures", category: "scroll")

    /// Off in apps where gestures are off: three fingers scroll there as macOS does.
    var allowed: Bool {
        get { lock.lock(); defer { lock.unlock() }; return allowedValue }
        set { lock.lock(); allowedValue = newValue; lock.unlock(); if !newValue { setThreeFingersDown(false) } }
    }

    @discardableResult
    func start() -> Bool {
        guard thread == nil else { return true }
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        guard let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: CGEventMask(1 << CGEventType.scrollWheel.rawValue),
                                              callback: drawScrollBlockerCallback, userInfo: refcon) else {
            logger.error("scroll tap refused")
            return false
        }
        tap = created
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let self, let tap = self.tap else { ready.signal(); return }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            // Off until three fingers land.
            CGEvent.tapEnable(tap: tap, enable: false)
            self.runLoop = CFRunLoopGetCurrent()
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "MacTools.DrawGestures.scroll"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
        ready.wait()
        return true
    }

    func stop() {
        lock.lock()
        let tap = self.tap, runLoop = self.runLoop
        self.tap = nil; self.runLoop = nil; self.thread = nil
        threeFingersDown = false
        lock.unlock()
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let runLoop {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                CFMachPortInvalidate(tap)
                CFRunLoopStop(runLoop)
            }
            CFRunLoopWakeUp(runLoop)
        }
    }

    /// Called from the trackpad frame thread when exactly three fingers land or leave.
    func setThreeFingersDown(_ down: Bool) {
        lock.lock()
        guard down != threeFingersDown else { lock.unlock(); return }
        threeFingersDown = down && allowedValue
        let now = ProcessInfo.processInfo.systemUptime
        if !down, swallowingUntil > 0 { swallowingUntil = now + Self.momentumGrace }
        let enable = threeFingersDown || swallowingUntil > now
        let tap = self.tap
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: enable) }
    }

    /// The touch was not a stroke: scrolling passes again straight away, nothing left to swallow.
    func release() {
        lock.lock()
        threeFingersDown = false
        swallowingUntil = 0
        let tap = self.tap
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock(); let tap = self.tap, keep = threeFingersDown; lock.unlock()
            if let tap, keep { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .scrollWheel, !MacToolsSyntheticInputEvent.isMarked(event) else { return Unmanaged.passUnretained(event) }
        let now = ProcessInfo.processInfo.systemUptime
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        lock.lock()
        defer { lock.unlock() }
        if threeFingersDown {
            // Keep swallowing this scroll's momentum after the lift.
            swallowingUntil = .greatestFiniteMagnitude
            return nil
        }
        if swallowingUntil > now {
            // Momentum of a three-finger scroll; a fresh two-finger scroll (phase began) or a mouse
            // wheel (no phase at all) is the user's and passes.
            if phase == 1 || (phase == 0 && momentum == 0) {
                swallowingUntil = 0
                disableLater()
                return Unmanaged.passUnretained(event)
            }
            if momentum == 3 { swallowingUntil = 0; disableLater() }
            return nil
        }
        swallowingUntil = 0
        disableLater()
        return Unmanaged.passUnretained(event)
    }

    /// Switches the tap off once nothing is left to swallow (called with the lock held).
    private func disableLater() {
        guard !threeFingersDown, let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
    }
}

private func drawScrollBlockerCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                                       _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<DrawScrollBlocker>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
