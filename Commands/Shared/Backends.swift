import AppKit

/// How generated commands do their work: through a link MacTools handles, or by running one of
/// your shortcuts in the background (for things only Shortcuts can do, like Bluetooth or Do Not
/// Disturb). The shortcut keeps working as the command's engine; turn off its Show in Spotlight
/// so only the command shows.
enum Backend {
    @MainActor
    static func open(_ link: String) throws {
        guard let url = URL(string: link), NSWorkspace.shared.open(url) else {
            throw CommandError("Couldn't open \(link). Is MacTools running?")
        }
    }

    static func runShortcut(_ name: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", name]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CommandError("The “\(name)” shortcut didn't run. Is it still in Shortcuts?")
        }
    }
}
