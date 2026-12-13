import AppKit
import CoreAudio
import CoreGraphics
import CoreMediaIO
import Intents

// Local state, read on every check. All of it is cheap enough to poll every
// few seconds; none of it touches the network.

enum Activity {
    /// Seconds since the last keypress or mouse move. `hidSystemState` covers
    /// physical input only, so a long build or a film still reads as away.
    static var idleSeconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .init(rawValue: ~0)!)
    }

    /// The frontmost app. `NSWorkspace` gives us this without Accessibility
    /// permission — that's only needed for window titles.
    @MainActor
    static var frontmost: (name: String?, bundleID: String?) {
        let app = NSWorkspace.shared.frontmostApplication
        return (app?.localizedName, app?.bundleIdentifier)
    }
}

/// Watches for the screen being locked, the screensaver starting, or the
/// displays sleeping — all clearer signs you've walked off than five quiet
/// minutes.
@MainActor
final class AwayMonitor {
    private(set) var locked = false
    private(set) var screensaver = false
    private(set) var displaysAsleep = false
    var changed: (() -> Void)?

    var isAway: Bool { locked || screensaver || displaysAsleep }

    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    func start() {
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, "com.apple.screenIsLocked") { $0.locked = true }
        observe(distributed, "com.apple.screenIsUnlocked") { $0.locked = false }
        observe(distributed, "com.apple.screensaver.didstart") { $0.screensaver = true }
        observe(distributed, "com.apple.screensaver.didstop") { $0.screensaver = false }

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.screensDidSleepNotification.rawValue) { $0.displaysAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification.rawValue) { $0.displaysAsleep = false }
    }

    private func observe(_ center: NotificationCenter, _ name: String, _ update: @escaping @MainActor (AwayMonitor) -> Void) {
        let token = center.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                update(self)
                self.changed?()
            }
        }
        tokens.append((center, token))
    }
}

/// "In a call": the camera is on, or something is using the microphone.
///
/// On macOS 14+ CoreAudio says *which* processes are recording, so dictation
/// tools can be ignored by bundle ID. Earlier systems only say whether any
/// input device is running, which can't tell a call from dictation.
@MainActor
final class CallDetector {
    /// Microphone users that aren't calls. Extended from config.
    static let defaultIgnored: Set<String> = [
        "com.superduper.superwhisper",
        "com.apple.CoreSpeech",
        "com.apple.assistantd",
        "com.apple.Siri",
        "com.apple.SpeechRecognitionCore.speechrecognitiond",
        "com.apple.accessibility.heard",
    ]

    /// Mic-only use has to last this long to count. A call lasts minutes; a
    /// voice memo or a "hey Siri" doesn't.
    private static let micSustain: TimeInterval = 15

    var ignored: Set<String> = defaultIgnored
    private var micSince: Date?

    func inCall(now: Date = .now) -> Bool {
        if Self.cameraInUse() { return true }

        if microphoneInUse() {
            let since = micSince ?? now
            micSince = since
            return now.timeIntervalSince(since) >= Self.micSustain
        }
        micSince = nil
        return false
    }

    // MARK: Camera

    private static func cameraInUse() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return false }

        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == 0 else { return false }

        address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
        return devices.contains { device in
            var running: UInt32 = 0
            var got: UInt32 = 0
            let ok = CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &got, &running)
            return ok == 0 && running != 0
        }
    }

    // MARK: Microphone

    private func microphoneInUse() -> Bool {
        if let processes = Self.recordingProcesses() {
            let own = Bundle.main.bundleIdentifier
            return processes.contains { !ignored.contains($0) && $0 != own }
        }
        return Self.anyInputDeviceRunning()
    }

    /// Bundle IDs of processes with active input, or nil where the system
    /// doesn't support asking (before macOS 14).
    private static func recordingProcesses() -> [String]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let processes: [AudioObjectID] = audioArray(system, kAudioHardwarePropertyProcessObjectList) else {
            return nil
        }

        return processes.compactMap { process in
            guard audioFlag(process, kAudioProcessPropertyIsRunningInput) else { return nil }

            var address = globalAddress(kAudioProcessPropertyBundleID)
            var name: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &name) == noErr else { return "" }
            // Helpers without a bundle (an empty ID) still count — a browser
            // tab on a call records through one.
            return (name?.takeRetainedValue() as String?) ?? ""
        }
    }

    private static func anyInputDeviceRunning() -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let devices: [AudioObjectID] = audioArray(system, kAudioHardwarePropertyDevices) else { return false }

        return devices.contains { device in
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else {
                return false
            }
            return audioFlag(device, kAudioDevicePropertyDeviceIsRunningSomewhere)
        }
    }

    private static func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func audioFlag(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = globalAddress(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }

    private static func audioArray(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID]? {
        var address = globalAddress(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return nil }
        return ids
    }
}

/// Whether a Focus mode (Do Not Disturb, Work, …) is on. Only the yes/no is
/// ever broadcast — never which mode.
///
/// macOS offers two routes and neither is guaranteed:
///
/// 1. `INFocusStatusCenter`, the public API. It asks the user once, but
///    macOS may refuse it to an app without Apple-issued entitlements.
/// 2. `~/Library/DoNotDisturb/DB/Assertions.json`, which records Focus modes
///    switched on by hand. Reading it needs Full Disk Access.
///
/// If neither works, `isFocused` is nil and the menu says so.
@MainActor
final class FocusDetector {
    private var requested = false

    func requestAccess() {
        guard !requested else { return }
        requested = true
        // Asking without a usage description in Info.plist doesn't fail — TCC
        // kills the process. A bare `swift run` binary has no Info.plist, so
        // it falls back to the Assertions file.
        guard Bundle.main.object(forInfoDictionaryKey: "NSFocusStatusUsageDescription") != nil else { return }
        if INFocusStatusCenter.default.authorizationStatus == .notDetermined {
            INFocusStatusCenter.default.requestAuthorization { _ in }
        }
    }

    var isFocused: Bool? {
        if INFocusStatusCenter.default.authorizationStatus == .authorized,
           let focused = INFocusStatusCenter.default.focusStatus.isFocused {
            return focused
        }
        return Self.fromAssertions()
    }

    private static let assertions = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")

    private static func fromAssertions() -> Bool? {
        guard let data = try? Data(contentsOf: assertions),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = json["data"] as? [[String: Any]]
        else { return nil }

        return entries.contains { entry in
            !((entry["storeAssertionRecords"] as? [Any]) ?? []).isEmpty
        }
    }
}
