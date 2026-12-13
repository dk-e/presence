import Foundation

/// Decides whether the frontmost app gets broadcast, and what it's called.
///
/// ```json
/// "apps": {
///   "mode": "allow",
///   "list": ["Ghostty", "com.figma.Desktop"],
///   "rename": { "Code": "VS Code" }
/// }
/// ```
///
/// Entries match either the app's display name or its bundle ID, ignoring
/// case. Bundle IDs are the safer choice: they don't change with the language
/// or a rebrand.
public struct AppFilter: Decodable, Equatable, Sendable {
    public enum Mode: String, Decodable, Sendable {
        /// Only apps on the list are shown; everything else is withheld.
        case allow
        /// Everything is shown except apps on the list.
        case deny
    }

    public var mode: Mode
    public var list: [String]
    public var rename: [String: String]

    public init(mode: Mode = .deny, list: [String] = [], rename: [String: String] = [:]) {
        self.mode = mode
        self.list = list
        self.rename = rename
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .deny
        list = try c.decodeIfPresent([String].self, forKey: .list) ?? []
        rename = try c.decodeIfPresent([String: String].self, forKey: .rename) ?? [:]
    }

    private enum CodingKeys: String, CodingKey { case mode, list, rename }

    /// The name to broadcast, or nil to withhold the app entirely.
    public func display(name: String?, bundleID: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }

        let keys = [name, bundleID].compactMap { $0?.lowercased() }
        let listed = list.contains { keys.contains($0.lowercased()) }

        switch mode {
        case .allow where !listed: return nil
        case .deny where listed: return nil
        default: break
        }

        let renamed = rename.first { keys.contains($0.key.lowercased()) }?.value
        return renamed ?? name
    }
}
