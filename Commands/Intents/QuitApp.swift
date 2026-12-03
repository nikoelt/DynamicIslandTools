@preconcurrency import AppIntents
import AppKit

struct QuitAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Quit App"
    static let description = IntentDescription("Quits a running app, as ⌘Q does.")
    static let openAppWhenRun = false

    @Parameter(title: "App")
    var app: RunningAppEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Quit \(\.$app)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let instances = app.instances
        guard !instances.isEmpty else { throw CommandError("“\(app.name)” isn't running any more.") }
        // Asks the app to quit, as ⌘Q does: it may still ask to save a document first.
        guard instances.map({ $0.terminate() }).contains(true) else {
            throw CommandError("“\(app.name)” didn't quit. It may be waiting for you to save a document.")
        }
        return .result(dialog: "Quit “\(app.name)”.")
    }
}

struct CommandShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: QuitAppIntent(), phrases: ["Quit an app with \(.applicationName)"],
                    shortTitle: "Quit App", systemImageName: "xmark")
    }
}
