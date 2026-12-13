import Foundation

/// The JSON body POSTed to the endpoint.
///
/// ```json
/// { "afk": false, "app": "Ghostty", "ttl": 300 }
/// { "afk": true, "ttl": 900, "call": false }
/// { "offline": true }
/// ```
///
/// Optional fields are left out rather than sent as null, so an endpoint
/// written for the original `{ afk, app }` shape keeps working.
public struct Beat: Encodable, Equatable, Sendable {
    public var afk: Bool?
    public var app: String?
    /// Seconds the server should trust this beat before presuming the Mac
    /// gone. Set by the client because only the client knows when it'll next
    /// beat — the server no longer has to be kept in step by hand.
    public var ttl: Int?
    public var device: String?
    public var call: Bool?
    public var focus: Bool?
    public var offline: Bool?

    public static func offline(device: String?) -> Beat {
        Beat(device: device, offline: true)
    }

    public init(
        afk: Bool? = nil,
        app: String? = nil,
        ttl: Int? = nil,
        device: String? = nil,
        call: Bool? = nil,
        focus: Bool? = nil,
        offline: Bool? = nil
    ) {
        self.afk = afk
        self.app = app
        self.ttl = ttl
        self.device = device
        self.call = call
        self.focus = focus
        self.offline = offline
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)) ?? Data("{}".utf8)
    }
}
