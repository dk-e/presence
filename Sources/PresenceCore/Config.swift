import Foundation

/// Everything read from `~/.config/presence/config.json`.
///
/// Only `endpoint` is required. Read from a file rather than the environment —
/// a menubar app launched from Finder or a login item doesn't inherit a shell.
public struct Config: Decodable, Equatable, Sendable {
    public var endpoint: URL

    /// Bearer token for the endpoint. Optional: when absent, the app looks in
    /// the Keychain instead (service `presence`, account `secret`).
    public var secret: String?

    /// Names this Mac, for people with more than one. Omit for a single
    /// machine. It is shown publicly by the example endpoints.
    public var device: String?

    /// Seconds between beats while you're active. Defaults to 60.
    public var interval: TimeInterval?

    /// Which frontmost apps are worth broadcasting, and under what name.
    public var apps: AppFilter?

    /// Extra signals, all off unless switched on here.
    public var report: Report?

    public struct Report: Decodable, Equatable, Sendable {
        /// Broadcast `call: true` while the camera or microphone is in use.
        public var calls: Bool?
        /// Broadcast `focus: true` while a Focus mode is on.
        public var focus: Bool?
        /// Bundle IDs whose microphone use isn't a call — dictation tools,
        /// voice assistants. Added to the built-in list, not replacing it.
        public var ignoreMicrophone: [String]?

        public init(calls: Bool? = nil, focus: Bool? = nil, ignoreMicrophone: [String]? = nil) {
            self.calls = calls
            self.focus = focus
            self.ignoreMicrophone = ignoreMicrophone
        }
    }

    public init(
        endpoint: URL,
        secret: String? = nil,
        device: String? = nil,
        interval: TimeInterval? = nil,
        apps: AppFilter? = nil,
        report: Report? = nil
    ) {
        self.endpoint = endpoint
        self.secret = secret
        self.device = device
        self.interval = interval
        self.apps = apps
        self.report = report
    }

    public var reportsCalls: Bool { report?.calls ?? false }
    public var reportsFocus: Bool { report?.focus ?? false }

    /// Clamped so a typo can't hammer the endpoint or let presence go stale
    /// between beats.
    public var activeInterval: TimeInterval {
        min(max(interval ?? 60, 15), 600)
    }

    public static let defaultPath: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/presence/config.json")

    /// `PRESENCE_CONFIG` overrides the path — handy for pointing a dev build at
    /// a local endpoint without touching the real config.
    public static func path(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["PRESENCE_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return defaultPath
    }

    public enum LoadError: Error, Equatable {
        case missing
        case malformed(String)
    }

    public static func load(from path: URL) -> Result<Config, LoadError> {
        guard let data = try? Data(contentsOf: path) else { return .failure(.missing) }
        return decode(data)
    }

    public static func decode(_ data: Data) -> Result<Config, LoadError> {
        do {
            return .success(try JSONDecoder().decode(Config.self, from: data))
        } catch let DecodingError.keyNotFound(key, _) {
            return .failure(.malformed("missing \"\(key.stringValue)\""))
        } catch let DecodingError.typeMismatch(_, context), let DecodingError.valueNotFound(_, context) {
            let key = context.codingPath.map(\.stringValue).joined(separator: ".")
            return .failure(.malformed("bad value for \"\(key)\""))
        } catch let DecodingError.dataCorrupted(context) {
            let key = context.codingPath.map(\.stringValue).joined(separator: ".")
            return .failure(.malformed(key.isEmpty ? "not valid JSON" : "bad value for \"\(key)\""))
        } catch {
            return .failure(.malformed("not valid JSON"))
        }
    }
}
