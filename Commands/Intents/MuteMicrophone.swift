@preconcurrency import AppIntents
import CoreAudio

/// Mutes or unmutes the current microphone with the system's own mute switch, the one MacTools'
/// Microphone Mute uses too, so both show the same state. Done here rather than through
/// MacTools' run link, which always asks for confirmation when another app starts it.
/// Named CommandIntent like the generated commands, so its quick key keeps working.
struct CommandIntent: AppIntent {
    static let title: LocalizedStringResource = "Mute Microphone"
    static let description = IntentDescription("Mutes or unmutes the microphone.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let device = Microphone.current() else { throw CommandError("There's no microphone to mute.") }
        guard let muted = Microphone.isMuted(device) else {
            throw CommandError("This microphone can't be muted by the system.")
        }
        guard Microphone.setMuted(device, !muted) else { throw CommandError("Couldn't change the microphone's mute.") }
        return .result(dialog: muted ? "Microphone on." : "Microphone muted.")
    }
}

enum Microphone {
    private static let muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain)

    static func current() -> AudioDeviceID? {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static func isMuted(_ device: AudioDeviceID) -> Bool? {
        var address = muteAddress
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var mute: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &mute) == noErr ? mute != 0 : nil
    }

    static func setMuted(_ device: AudioDeviceID, _ muted: Bool) -> Bool {
        var address = muteAddress
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { return false }
        var mute: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &mute) == noErr
    }
}

struct CommandShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CommandIntent(), phrases: ["Mute Microphone with \(.applicationName)"],
                    shortTitle: "Mute Microphone", systemImageName: "mic.slash.fill")
    }
}
