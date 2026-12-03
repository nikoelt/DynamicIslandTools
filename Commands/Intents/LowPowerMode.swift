@preconcurrency import AppIntents
import Foundation

/// Turns Low Power Mode on or off, for battery and power adapter alike. Return toggles it; Tab
/// offers On and Off with the current one marked, so you can see the state before choosing.
/// Changing it needs root, so it runs `pmset` through a sudo rule that allows exactly these two
/// commands without a password (see docs/dynamic-island-tools/spotlight-commands.md).
struct LowPowerModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Low Power Mode"
    static let description = IntentDescription("Turns Low Power Mode on or off.")
    static let openAppWhenRun = false

    @Parameter(title: "Mode")
    var mode: PowerModeChoice?

    static var parameterSummary: some ParameterSummary {
        Summary("Low Power Mode \(\.$mode)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let isOn = try PowerMode.isLowPower()
        let turnOn = mode.map { $0.id == PowerModeChoice.on } ?? !isOn
        if turnOn != isOn { try PowerMode.set(lowPower: turnOn) }
        return .result(dialog: turnOn ? "Low Power Mode is on." : "Low Power Mode is off.")
    }
}

/// On or Off, as Spotlight lists them after Tab; the current one reads "On · now" or "Off · now".
struct PowerModeChoice: AppEntity, Identifiable, Sendable {
    static let on = "on"
    static let off = "off"
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Mode")
    static let defaultQuery = PowerModeQuery()

    let id: String
    let isCurrent: Bool

    var displayRepresentation: DisplayRepresentation {
        let name = id == Self.on ? "On" : "Off"
        return DisplayRepresentation(title: "\(isCurrent ? "\(name) · now" : name)")
    }

    static func both() -> [PowerModeChoice] {
        let isOn = (try? PowerMode.isLowPower()) ?? false
        return [PowerModeChoice(id: on, isCurrent: isOn), PowerModeChoice(id: off, isCurrent: !isOn)]
    }
}

struct PowerModeQuery: EntityQuery, Sendable {
    init() {}
    func entities(for identifiers: [String]) async throws -> [PowerModeChoice] {
        PowerModeChoice.both().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [PowerModeChoice] { PowerModeChoice.both() }
}

enum PowerMode {
    /// macOS's power mode now: 0 automatic, 1 low power, 2 high power.
    static func isLowPower() throws -> Bool {
        let (_, output) = try run("/usr/bin/pmset", ["-g"])
        let line = output.split(separator: "\n").first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("powermode") }
        guard let value = line?.split(separator: " ").last.flatMap({ Int($0) }) else {
            throw CommandError("Couldn't read the current power mode.")
        }
        return value == 1
    }

    static func set(lowPower: Bool) throws {
        let (status, _) = try run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "powermode", lowPower ? "1" : "0"])
        guard status == 0 else {
            throw CommandError("Low Power Mode needs its one-time permission. See the Spotlight commands guide.")
        }
    }

    private static func run(_ path: String, _ arguments: [String]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

struct CommandShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LowPowerModeIntent(), phrases: ["Toggle Low Power Mode with \(.applicationName)"],
                    shortTitle: "Low Power Mode", systemImageName: "battery.25percent")
    }
}
