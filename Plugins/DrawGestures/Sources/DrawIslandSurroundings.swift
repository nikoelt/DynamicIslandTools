import AppKit
import ApplicationServices

// The same tested reads Island Downloads makes: the system island, MenuBarAgent's Live
// Activities and the free menu-bar space either side.

/// The island, the menu bar and MenuBarAgent's Live Activities as one read, off the main thread.
struct DrawIslandSurroundings {
    /// The system island to attach to, in AppKit coordinates.
    let island: CGRect
    /// A compact system Live Activity holds the island.
    let systemActivity: Bool
    let leftLimit: CGFloat
    let rightLimit: CGFloat
    /// The status item nearest the island, watched for moves and resizes.
    let nearestItem: AXUIElement?
}

enum DrawIslandAX {
    static let queue = DispatchQueue(label: "MacTools.DrawGestures.island", qos: .userInitiated)

    static func value(_ element: AXUIElement, _ attribute: String, timeout: Float = 0.1) -> CFTypeRef? {
        guard AXUIElementSetMessagingTimeout(element, timeout) == .success else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String {
        value(element, attribute) as? String ?? ""
    }

    static func children(_ element: AXUIElement, timeout: Float = 0.1) -> [AXUIElement]? {
        guard AXUIElementSetMessagingTimeout(element, timeout) == .success else { return nil }
        var result: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &result)
        if error == .noValue || error == .attributeUnsupported { return [] }
        guard error == .success else { return nil }
        return result as? [AXUIElement]
    }

    /// A frame in AX's top-left desktop coordinates.
    static func frame(_ element: AXUIElement, timeout: Float = 0.1) -> CGRect? {
        guard let rawPoint = value(element, kAXPositionAttribute, timeout: timeout),
              CFGetTypeID(rawPoint) == AXValueGetTypeID(),
              let rawSize = value(element, kAXSizeAttribute, timeout: timeout),
              CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(rawPoint, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeDowncast(rawSize, to: AXValue.self), .cgSize, &size),
              point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func isMenuBarAgent(_ app: NSRunningApplication) -> Bool {
        app.executableURL?.lastPathComponent == "MenuBarAgent" || app.localizedName == "MenuBarAgent"
            || app.bundleURL?.lastPathComponent == "MenuBarAgent.app"
    }

    /// nil when anything needed can't be read: unknown space is never assumed free, and an
    /// expanded system activity owns the island.
    static func surroundings(restingIsland: CGRect, screen: CGRect, desktopTop: CGFloat,
                             frontPID: pid_t?, agentPID: pid_t?) -> DrawIslandSurroundings? {
        guard let agentPID else { return nil }
        let agent = AXUIElementCreateApplication(agentPID)
        guard let windows = value(agent, kAXWindowsAttribute, timeout: 0.2) as? [AXUIElement] else { return nil }

        // MenuBarAgent hosts Live Activities in a full-screen AXUnknown window.
        var activities: [CGRect] = []
        var budget = 250
        var complete = true
        func walk(_ element: AXUIElement, depth: Int) {
            guard complete else { return }
            guard budget > 0, depth < 16 else { complete = false; return }
            budget -= 1
            let subrole = string(element, kAXSubroleAttribute)
            if subrole == "AXLiveActivity" {
                if (value(element, "AXHidden") as? Bool) == true { return }
                guard let raw = frame(element, timeout: 0.2), raw.width > 0, raw.height > 0 else { complete = false; return }
                activities.append(CGRect(x: raw.minX, y: desktopTop - raw.maxY, width: raw.width, height: raw.height))
                return
            }
            guard let children = children(element, timeout: 0.2) else { complete = false; return }
            for child in children { walk(child, depth: depth + 1) }
        }
        for window in windows where string(window, kAXSubroleAttribute) == "AXUnknown" { walk(window, depth: 0) }
        guard complete else { return nil }
        let visible = activities.filter { $0.intersects(screen) }
        // An expanded system activity owns the island and the space around it.
        guard visible.allSatisfy({ $0.height <= 60 && $0.width <= screen.width * 0.8 }) else { return nil }
        let attached = visible.filter {
            $0.minY >= restingIsland.minY - 60 && abs($0.midX - restingIsland.midX) <= restingIsland.width
        }.min { $0.minY != $1.minY ? $0.minY < $1.minY : abs($0.midX - restingIsland.midX) < abs($1.midX - restingIsland.midX) }
        let island = attached ?? restingIsland

        var left = screen.minX
        if let frontPID {
            let app = AXUIElementCreateApplication(frontPID)
            var raw: CFTypeRef?
            guard AXUIElementSetMessagingTimeout(app, 0.1) == .success else { return nil }
            let error = AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &raw)
            if error == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() {
                guard let menus = children(unsafeDowncast(raw, to: AXUIElement.self)) else { return nil }
                for menu in menus {
                    guard let frame = frame(menu) else { return nil }
                    if frame.width > 0, frame.midX < island.midX { left = max(left, frame.maxX) }
                }
            } else if error != .noValue, error != .attributeUnsupported {
                return nil
            }
        }
        var right = screen.maxX
        var nearest: AXUIElement?
        // MenuBarAgent hosts every status item as a group in its menu-bar-high AXDialog window.
        for window in windows where string(window, kAXSubroleAttribute) == "AXDialog" {
            guard let groups = children(window, timeout: 0.2) else { return nil }
            for group in groups {
                guard let frame = frame(group) else { return nil }
                if frame.width > 0, frame.midX > island.midX, frame.minX < right { right = frame.minX; nearest = group }
            }
        }
        // The system's own detached activities are obstacles too.
        for frame in visible where !frame.intersects(island.insetBy(dx: 2, dy: 0)) {
            if frame.midX < island.midX { left = max(left, frame.maxX) } else { right = min(right, frame.minX) }
        }
        return DrawIslandSurroundings(island: island, systemActivity: attached != nil,
                                          leftLimit: left, rightLimit: right, nearestItem: nearest)
    }
}

@MainActor
enum DrawIslandGeometry {
    /// These features are built for the floating camera island of the MacBook Pro that came with
    /// macOS 27: a short pill just below the top of the display. A classic notch (wide, reaching
    /// the display edge) is not one, and neither is an earlier macOS; there the feature stays off.
    static func isCameraIsland(_ anchor: CGRect) -> Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0))
            && anchor.width < anchor.height * 3
    }

    /// The camera housing between the built-in display's two menu-bar areas, on the camera island only.
    static func notchAnchor() -> CGRect? {
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  CGDisplayIsBuiltin(id.uint32Value) != 0, CGDisplayIsActive(id.uint32Value) != 0,
                  let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
                  !left.isEmpty, !right.isEmpty else { continue }
            let height = max(left.height, right.height)
            let width = screen.frame.width - left.width - right.width
            guard height > 0, width > 0 else { continue }
            let anchor = CGRect(x: screen.frame.minX + left.width, y: screen.frame.maxY - height, width: width, height: height)
            return isCameraIsland(anchor) ? anchor : nil
        }
        return nil
    }

    /// The system island at rest: the camera housing, a few points below the top of a floating cutout.
    static func restingIsland(for anchor: CGRect) -> CGRect {
        let inset = anchor.width >= anchor.height * 3 ? 0 : min(6, anchor.height * 0.2)
        return CGRect(x: anchor.minX, y: anchor.minY, width: anchor.width, height: anchor.height - inset)
    }
}
