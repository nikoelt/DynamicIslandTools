@preconcurrency import AppIntents
import Foundation

/// Sets the battery charge limit. Tab offers 100% until tomorrow (macOS goes back to the previous
/// limit the next day), 100%, and 80%, with the current limit marked "· now". macOS reports the
/// limit through `pmset -g battlimit` but has no command to set it, so each choice runs a shortcut
/// holding Apple's Set Battery Charge Limit action ("Charge Limit 100 Until Tomorrow",
/// "Charge Limit 100", "Charge Limit 80"), kept out of Spotlight.
struct CommandIntent: AppIntent {
    static let title: LocalizedStringResource = "Charge Limit"
    static let description = IntentDescription("Sets the battery charge limit to 80% or 100%.")
    static let openAppWhenRun = false

    @Parameter(title: "Limit")
    var limit: ChargeLimitChoice

    static var parameterSummary: some ParameterSummary {
        Summary("Charge Limit \(\.$limit)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try Backend.runShortcut(limit.shortcut)
        return .result(dialog: "\(limit.done)")
    }
}

struct ChargeLimitChoice: AppEntity, Identifiable, Sendable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Limit")
    static let defaultQuery = ChargeLimitQuery()

    let id: String
    let isCurrent: Bool

    var title: String {
        switch id {
        case "100-until-tomorrow": "100% until tomorrow"
        case "100": "100%"
        default: "80%"
        }
    }

    var shortcut: String {
        switch id {
        case "100-until-tomorrow": "Charge Limit 100 Until Tomorrow"
        case "100": "Charge Limit 100"
        default: "Charge Limit 80"
        }
    }

    var done: String {
        switch id {
        case "100-until-tomorrow": "Charging to 100% until tomorrow."
        case "100": "Charging to 100%."
        default: "Charging to 80%."
        }
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(isCurrent ? "\(title) · now" : title)")
    }

    static func all() -> [ChargeLimitChoice] {
        let current = currentLimit()
        return [ChargeLimitChoice(id: "100-until-tomorrow", isCurrent: false),
                ChargeLimitChoice(id: "100", isCurrent: current == 100),
                ChargeLimitChoice(id: "80", isCurrent: current == 80)]
    }

    /// The limit macOS is applying now; 100 when there is none.
    static func currentLimit() -> Int? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "battlimit"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard let line = output.split(separator: "\n").first(where: { $0.contains("chargeSocLimitSoc") }) else { return 100 }
        return Int(line.filter(\.isNumber))
    }
}

struct ChargeLimitQuery: EntityQuery, Sendable {
    init() {}
    func entities(for identifiers: [String]) async throws -> [ChargeLimitChoice] {
        ChargeLimitChoice.all().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [ChargeLimitChoice] { ChargeLimitChoice.all() }
}

struct CommandShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CommandIntent(), phrases: ["Set the charge limit with \(.applicationName)"],
                    shortTitle: "Charge Limit", systemImageName: "battery.100percent.bolt")
    }
}
