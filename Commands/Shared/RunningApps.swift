@preconcurrency import AppIntents
import AppKit

/// A running app with a Dock icon, as Spotlight offers it when you press Tab on a command.
/// Identified by its bundle identifier, so every instance of that app is meant.
struct RunningAppEntity: AppEntity, Identifiable, Sendable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "App")
    static let defaultQuery = RunningAppQuery()

    let id: String
    let name: String
    let icon: Data?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: icon.map { DisplayRepresentation.Image(data: $0) })
    }

    /// Apps with a Dock icon, by name. Background helpers, including these commands, have none.
    @MainActor
    static func running() -> [RunningAppEntity] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { app -> RunningAppEntity? in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }
            return RunningAppEntity(id: id, name: app.localizedName ?? id, icon: iconData(app.icon))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @MainActor
    private static func iconData(_ icon: NSImage?) -> Data? {
        guard let icon,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    @MainActor
    var instances: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: id)
    }
}

struct RunningAppQuery: EntityStringQuery, Sendable {
    init() {}

    func entities(for identifiers: [RunningAppEntity.ID]) async throws -> [RunningAppEntity] {
        await MainActor.run { RunningAppEntity.running().filter { identifiers.contains($0.id) } }
    }

    func entities(matching string: String) async throws -> [RunningAppEntity] {
        await MainActor.run { RunningAppEntity.running().filter { $0.name.localizedCaseInsensitiveContains(string) } }
    }

    func suggestedEntities() async throws -> [RunningAppEntity] {
        await MainActor.run { RunningAppEntity.running() }
    }
}

struct CommandError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
