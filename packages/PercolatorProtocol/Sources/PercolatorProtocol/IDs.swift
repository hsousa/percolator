import Foundation

/// Stable identifier of a Mac running `percolatord` (a lowercase slug, never containing ":").
public struct HostID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

public enum ProjectTag {}
public enum SessionTag {}
public enum AgentTag {}
public enum TerminalTag {}
public enum BrowserTabTag {}
public enum GroupTag {}
/// Added in 231 (#1579).
public enum SpaceTag {}
/// Added in 67 (#290).
public enum SimulatorTabTag {}
/// Added in 88 (#475).
public enum PreviewTabTag {}
public enum PanelTabTag {}

/// An ID that is unique across hosts. Wire form: `"<host>:<local>"`.
public struct QualifiedID<Tag>: Hashable, Sendable, CustomStringConvertible {
    public let host: HostID
    public let local: String

    public init(host: HostID, local: String = UUID().uuidString.lowercased()) {
        self.host = host
        self.local = local
    }

    public init?(string: String) {
        guard let separator = string.firstIndex(of: ":") else { return nil }
        let host = String(string[..<separator])
        let local = String(string[string.index(after: separator)...])
        guard !host.isEmpty, !local.isEmpty else { return nil }
        self.init(host: HostID(rawValue: host), local: local)
    }

    public var description: String { "\(host.rawValue):\(local)" }
}

extension QualifiedID: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let id = QualifiedID(string: string) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid qualified ID: \(string)")
        }
        self = id
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

public typealias ProjectID = QualifiedID<ProjectTag>
public typealias SessionID = QualifiedID<SessionTag>
public typealias AgentID = QualifiedID<AgentTag>
public typealias TerminalID = QualifiedID<TerminalTag>
public typealias BrowserTabID = QualifiedID<BrowserTabTag>
public typealias GroupID = QualifiedID<GroupTag>
/// One of `SidebarLayout.spaces`. Added in 231 (#1579).
public typealias SpaceID = QualifiedID<SpaceTag>
/// A tab of `Session.simulatorTabs`. Added in 67 (#290).
public typealias SimulatorTabID = QualifiedID<SimulatorTabTag>
/// A tab of `Session.previewTabs`. Added in 88 (#475).
public typealias PreviewTabID = QualifiedID<PreviewTabTag>
/// A tab of `Session.panelTabs`. Added in 202 (#1416).
public typealias PanelTabID = QualifiedID<PanelTabTag>

/// Identifier of a Claude account in the host's registry: a slug of `[a-z0-9-]` (at most 64 characters, plus a `-N`
/// suffix when that slug is taken or was retired), `"default"` for the machine's own login. Deliberately not a
/// `QualifiedID`: accounts are per-host registry entries, never addressed across hosts.
public typealias AccountID = String
