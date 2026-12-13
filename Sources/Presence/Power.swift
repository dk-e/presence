import Foundation
import IOKit
import IOKit.pwr_mgt

/// System sleep and wake, via IOKit rather than `NSWorkspace`.
///
/// The difference matters. `NSWorkspace.willSleepNotification` is fire and
/// forget: the Mac often sleeps before an async request has left the machine,
/// so the "offline" beat never lands and the site shows you online for the
/// whole TTL. IOKit lets us hold sleep until the beat is sent, then
/// acknowledge with `IOAllowPowerChange`.
@MainActor
final class PowerMonitor {
    /// Called on the way down. Call `done` once the beat has gone (or failed);
    /// sleep is held until then, up to `sleepGrace`.
    var willSleep: ((_ done: @escaping @MainActor () -> Void) -> Void)?
    var didWake: (() -> Void)?

    /// macOS waits up to 30s for an acknowledgement; don't push our luck.
    private static let sleepGrace: TimeInterval = 5

    // `iokit_common_msg` values. The C macros aren't imported into Swift.
    private static let canSystemSleep: UInt32 = 0xE000_0270
    private static let systemWillSleep: UInt32 = 0xE000_0280
    private static let systemHasPoweredOn: UInt32 = 0xE000_0300

    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifier: io_object_t = 0

    func start() {
        guard rootPort == 0 else { return }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(refcon, &notifyPort, { refcon, _, type, argument in
            guard let refcon else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(refcon).takeUnretainedValue()
            let id = Int(bitPattern: argument)
            // The run loop source is on the main run loop, so this is the
            // main thread.
            MainActor.assumeIsolated { monitor.handle(type, id) }
        }, &notifier)

        guard rootPort != 0, let notifyPort else { return }
        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(),
            .commonModes
        )
    }

    private func handle(_ type: UInt32, _ id: Int) {
        switch type {
        case Self.canSystemSleep:
            // Idle sleep asking permission. Never veto it.
            IOAllowPowerChange(rootPort, id)

        case Self.systemWillSleep:
            guard let willSleep else {
                IOAllowPowerChange(rootPort, id)
                return
            }
            var allowed = false
            let allow: @MainActor () -> Void = { [rootPort] in
                guard !allowed else { return }
                allowed = true
                IOAllowPowerChange(rootPort, id)
            }
            willSleep(allow)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.sleepGrace))
                allow()
            }

        case Self.systemHasPoweredOn:
            didWake?()

        default:
            break
        }
    }
}
