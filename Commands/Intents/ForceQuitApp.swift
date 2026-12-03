@preconcurrency import AppIntents
import AppKit

struct ForceQuitAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Force Quit App"
    static let description = IntentDescription("Force quits a running app at once. Unsaved changes are lost.")
    static let openAppWhenRun = false

    @Parameter(title: "App")
    var app: RunningAppEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Force Quit \(\.$app)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let instances = app.instances
        guard !instances.isEmpty else { throw CommandError("“\(app.name)” isn't running any more.") }
        // Picking the app is the confirmation: commands never ask again.
        guard instances.map({ $0.forceTerminate() }).contains(true) else {
            throw CommandError("“\(app.name)” didn't quit.")
        }
        return .result(dialog: "Force quit “\(app.name)”.")
    }
}

struct CommandShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ForceQuitAppIntent(), phrases: ["Force quit an app with \(.applicationName)"],
                    shortTitle: "Force Quit App", systemImageName: "bolt.fill")
    }
}
