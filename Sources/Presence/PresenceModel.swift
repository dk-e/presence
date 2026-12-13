import AppKit
import PresenceCore
import ServiceManagement

@MainActor
final class PresenceModel: ObservableObject {
    enum Phase: Equatable {
        case starting
        case noConfig(String)
        case noSecret
        case online
        case idle
        case off
        case paused(until: Date)
        case asleep
        case unauthorized
        case httpError(Int)
        case unreachable

        /// Whether the site currently believes we're here.
        var isLive: Bool { self == .online || self == .idle }
    }

    @Published private(set) var phase: Phase = .starting
    /// What the site is being told you're using, for the menu.
    @Published private(set) var sharing: String?
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var inCall = false
    /// nil while Focus reporting is off or Focus can't be read.
    @Published private(set) var focused: Bool?
    @Published private(set) var focusUnavailable = false
    @Published private(set) var config: Config?
    @Published private(set) var loginItemError: String?

    /// Persisted, so switching broadcasting off survives a reboot. For a
    /// privacy switch, coming back on by itself would be the wrong default.
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            defaults.set(enabled, forKey: Keys.enabled)
            enabled ? resume() : goOffline(as: .off)
        }
    }

    @Published private(set) var pausedUntil: Date? {
        didSet { defaults.set(pausedUntil, forKey: Keys.pausedUntil) }
    }

    /// Idle long enough that I'm not at the desk, short enough to be honest.
    private static let afkAfter: TimeInterval = 5 * 60

    /// Local state is checked this often. It costs nothing — the network is
    /// only touched when the scheduler says so.
    private static let checkEvery: Duration = .seconds(5)

    private enum Keys {
        static let enabled = "enabled"
        static let pausedUntil = "pausedUntil"
    }

    private let defaults = UserDefaults.standard
    private let configPath = Config.path()

    private var client: Client?
    private var filter = AppFilter()
    private var scheduler = Scheduler(activeInterval: 60)
    private var asleep = false
    private var current: Task<Void, Never>?
    private var loop: Task<Void, Never>?

    private let power = PowerMonitor()
    private let away = AwayMonitor()
    private let network = NetworkMonitor()
    private let watcher = ConfigWatcher()
    private let calls = CallDetector()
    private let focus = FocusDetector()

    init() {
        enabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        pausedUntil = defaults.object(forKey: Keys.pausedUntil) as? Date

        reloadConfig()
        observe()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: Self.checkEvery, tolerance: .seconds(1))
            }
        }
    }

    // MARK: - Wiring

    private func observe() {
        power.willSleep = { [weak self] done in
            guard let self else { return done() }
            self.asleep = true
            self.goOffline(as: .asleep, then: done)
        }
        power.didWake = { [weak self] in
            guard let self else { return }
            self.asleep = false
            self.scheduler.reset()
            self.check()
        }
        power.start()

        away.changed = { [weak self] in self?.check() }
        away.start()

        network.cameBack = { [weak self] in
            guard let self else { return }
            self.scheduler.skipBackoff()
            self.check()
        }
        network.start()

        watcher.changed = { [weak self] in self?.reloadConfig() }
        watcher.watch(configPath)
    }

    // MARK: - Config

    func reloadConfig() {
        switch Config.load(from: configPath) {
        case .failure(.missing):
            apply(nil, phase: .noConfig("No config at \(Self.displayPath(configPath))"))
        case .failure(.malformed(let reason)):
            apply(nil, phase: .noConfig("Config error: \(reason)"))
        case .success(let config):
            guard let secret = config.secret ?? Keychain.secret() else {
                apply(nil, phase: .noSecret)
                return
            }
            // Editors often touch the folder more than once per save; an
            // unchanged config shouldn't cost a beat.
            if config == self.config, client?.secret == secret { return }
            self.config = config
            client = Client(endpoint: config.endpoint, secret: secret)
            filter = config.apps ?? AppFilter()
            scheduler = Scheduler(activeInterval: config.activeInterval)
            calls.ignored = CallDetector.defaultIgnored.union(config.report?.ignoreMicrophone ?? [])
            if config.reportsFocus { focus.requestAccess() }
            if !phase.isLive { phase = .starting }
            restorePausedPhase()
            check()
        }
    }

    private func apply(_ config: Config?, phase: Phase) {
        self.config = config
        client = nil
        self.phase = phase
        sharing = nil
    }

    private static func displayPath(_ url: URL) -> String {
        url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    // MARK: - Beating

    private var broadcasting: Bool {
        enabled && pausedUntil == nil && !asleep
    }

    /// Runs every few seconds and on every event. Reads local state, and beats
    /// only if the scheduler wants one.
    private func check(now: Date = .now) {
        // Not `now >= until`: on some macOS 27 builds Foundation's `Date >=`
        // and `<=` are weak symbols that resolve to null, and calling them
        // segfaults. `<` and `>` are fine.
        if let until = pausedUntil, !(now < until) {
            pausedUntil = nil
            scheduler.reset()
        }

        guard let client, let config, broadcasting, current == nil else { return }

        let afk = away.isAway || Activity.idleSeconds > Self.afkAfter
        let call = config.reportsCalls && calls.inCall(now: now)
        let focusState = config.reportsFocus ? focus.isFocused : nil

        update(\.inCall, call)
        update(\.focused, focusState)
        update(\.focusUnavailable, config.reportsFocus && focusState == nil)

        // Don't report an app while away — it's just whatever was open when
        // I walked off.
        let front = Activity.frontmost
        let app = afk ? nil : filter.display(name: front.name, bundleID: front.bundleID)
        update(\.sharing, app)

        let snapshot = Snapshot(afk: afk, call: call, focus: focusState ?? false)
        guard scheduler.shouldBeat(now: now, snapshot: snapshot) else { return }

        let beat = Beat(
            afk: afk,
            app: app,
            ttl: scheduler.ttl(for: snapshot),
            device: config.device,
            call: config.reportsCalls ? call : nil,
            focus: config.reportsFocus ? (focusState ?? false) : nil
        )

        scheduler.attempted(at: now)
        current = Task {
            let outcome = await client.send(beat)
            current = nil
            // Paused or asleep while this was in flight: the offline beat
            // queued behind it owns the phase now.
            guard broadcasting else { return }
            switch outcome {
            case .ok:
                scheduler.succeeded(snapshot, at: .now)
                lastSuccess = .now
                phase = afk ? .idle : .online
            default:
                scheduler.failed()
                phase = Self.phase(for: outcome)
            }
        }
    }

    /// Tells the site we're gone, after any beat already in flight — otherwise
    /// a slow "online" could land after the "offline" and win.
    private func goOffline(as phase: Phase, then done: (@MainActor () -> Void)? = nil) {
        self.phase = phase
        sharing = nil
        guard let client else { done?(); return }

        let prior = current
        let beat = Beat.offline(device: config?.device)
        current = Task {
            await prior?.value
            _ = await client.send(beat)
            current = nil
            done?()
        }
        scheduler.reset()
    }

    private func resume() {
        guard client != nil else { return }
        phase = .starting
        scheduler.reset()
        check()
    }

    private static func phase(for outcome: Client.Outcome) -> Phase {
        switch outcome {
        case .ok: .online
        case .unauthorized: .unauthorized
        case .http(let code): .httpError(code)
        case .unreachable: .unreachable
        }
    }

    private func update<T: Equatable>(_ key: ReferenceWritableKeyPath<PresenceModel, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    // MARK: - Pausing

    func pause(for duration: TimeInterval) {
        pause(until: Date.now.addingTimeInterval(duration))
    }

    func pauseUntilTomorrow() {
        let calendar = Calendar.current
        let tomorrow = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: .now)!)
        pause(until: tomorrow)
    }

    private func pause(until date: Date) {
        pausedUntil = date
        if enabled { goOffline(as: .paused(until: date)) }
    }

    func unpause() {
        pausedUntil = nil
        if enabled { resume() }
    }

    private func restorePausedPhase() {
        if !enabled {
            phase = .off
        } else if let pausedUntil, pausedUntil > .now {
            phase = .paused(until: pausedUntil)
        }
    }

    // MARK: - Quitting

    /// Quitting should read as offline on the site immediately, not after the
    /// TTL. Termination won't wait on async work, so block briefly.
    func shutdown() {
        loop?.cancel()
        guard let client, enabled, pausedUntil == nil else { return }
        client.sendAndWait(.offline(device: config?.device), timeout: 2)
    }

    // MARK: - Launch at login

    /// `SMAppService` needs a real app bundle — a bare `swift run` binary has
    /// no identity to register.
    var canLaunchAtLogin: Bool { Bundle.main.bundleIdentifier != nil }

    var launchesAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                loginItemError = SMAppService.mainApp.status == .requiresApproval
                    ? "Approve in System Settings → Login Items"
                    : nil
            } catch {
                loginItemError = error.localizedDescription
            }
        }
    }

    func openConfigFolder() {
        let folder = configPath.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}
