import AppKit
import SwiftUI

@main
struct PresenceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: delegate.model)
        } label: {
            MenuIcon(model: delegate.model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Owned here rather than by the scene, so quitting can reach it.
    let model = PresenceModel()

    private var signalSources: [DispatchSourceSignal] = []

    /// SwiftPM executables default to a regular app — no dock icon wanted.
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // `kill`, `launchctl bootout` and Ctrl-C would otherwise end the
        // process without `applicationWillTerminate`, skipping the offline
        // beat. Route them through a normal quit instead.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }
}

private struct MenuIcon: View {
    @ObservedObject var model: PresenceModel

    var body: some View {
        Image(systemName: symbol)
    }

    private var symbol: String {
        switch model.phase {
        case .online: "circle.fill"
        case .idle: "circle.lefthalf.filled"
        case .noConfig, .noSecret, .unauthorized, .httpError, .unreachable: "exclamationmark.circle"
        case .starting, .off, .paused, .asleep: "circle"
        }
    }
}

private struct MenuContent: View {
    @ObservedObject var model: PresenceModel

    var body: some View {
        Text(headline)

        if let detail {
            Text(detail)
        }

        if let lastSuccess = model.lastSuccess, model.phase.isLive {
            Text("Last sent \(lastSuccess.formatted(.relative(presentation: .named)))")
        }

        if model.config?.reportsCalls == true, model.inCall {
            Text("In a call")
        }
        if model.config?.reportsFocus == true {
            if model.focusUnavailable {
                Text("Focus unreadable — grant Full Disk Access")
            } else if model.focused == true {
                Text("Focus on")
            }
        }

        Divider()

        Toggle("Broadcasting", isOn: $model.enabled)

        Menu("Pause") {
            if model.pausedUntil != nil {
                Button("Resume Now") { model.unpause() }
                Divider()
            }
            Button("For 30 Minutes") { model.pause(for: 30 * 60) }
            Button("For 1 Hour") { model.pause(for: 60 * 60) }
            Button("For 4 Hours") { model.pause(for: 4 * 60 * 60) }
            Button("Until Tomorrow") { model.pauseUntilTomorrow() }
        }
        .disabled(!model.enabled)

        Divider()

        if model.canLaunchAtLogin {
            Toggle("Launch at Login", isOn: Binding(
                get: { model.launchesAtLogin },
                set: { model.launchesAtLogin = $0 }
            ))
            if let error = model.loginItemError {
                Text(error)
            }
        }

        Button("Reload Config") { model.reloadConfig() }
        Button("Open Config Folder") { model.openConfigFolder() }

        Divider()

        Button("Quit Presence") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var headline: String {
        switch model.phase {
        case .starting: "Starting…"
        case .noConfig(let message): message
        case .noSecret: "No secret in config or Keychain"
        case .online: "Online"
        case .idle: "Idle"
        case .off: "Off"
        case .paused(let until): "Paused until \(until.formatted(date: until.isToday ? .omitted : .abbreviated, time: .shortened))"
        case .asleep: "Asleep"
        case .unauthorized: "Rejected — check the secret"
        case .httpError(let code): "Error \(code)"
        case .unreachable: "Unreachable — retrying"
        }
    }

    /// What the site can see right now.
    private var detail: String? {
        guard model.phase.isLive else { return nil }
        if let app = model.sharing { return "Sharing: \(app)" }
        return model.phase == .idle ? "Sharing: nothing while away" : "Sharing: no app"
    }
}

private extension Date {
    var isToday: Bool { Calendar.current.isDateInToday(self) }
}
