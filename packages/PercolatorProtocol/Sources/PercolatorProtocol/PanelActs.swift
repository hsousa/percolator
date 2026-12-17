import Foundation

// Panel actions (#1424, ADR 0050): a person's click runs one daemon-owned verb; `panel.act` answers `PanelActed` with what
// only the clicking client can do, and every client draws each click's progress from `PanelView.acts`. Added in 207.

/// Where one click stands, by the key the client sent with it (`PanelActParams.key`). Shown by every client of the tab.
public enum PanelActState: Hashable, Sendable {
    case running
    /// The click's work failed: shown on its row or button until a newer tree or another click with the same key.
    case failed(String)
}

extension PanelActState: Codable {
    private enum CodingKeys: String, CodingKey { case state, message }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .state) {
        case "running": self = .running
        case "failed": self = .failed(container.lossy(forKey: .message) ?? "")
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .state, in: container, debugDescription: "Unknown act state \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .running:
            try container.encode("running", forKey: .state)
        case .failed(let message):
            try container.encode("failed", forKey: .state)
            try container.encode(message, forKey: .message)
        }
    }
}

/// `panel.act`'s answer (`.panelActed`) once the click's work is done. `effect` nil: the daemon did everything.
public struct PanelActed: Codable, Hashable, Sendable {
    public var effect: PanelClientEffect?

    public init(effect: PanelClientEffect? = nil) {
        self.effect = effect
    }

    private enum CodingKeys: String, CodingKey { case effect }

    /// Tolerant: an effect this build doesn't know reads nil (nothing to do).
    public init(from decoder: any Decoder) throws {
        effect = try decoder.container(keyedBy: CodingKeys.self).lossy(forKey: .effect)
    }
}

/// What only the clicking client can do after a click.
public enum PanelClientEffect: Hashable, Sendable {
    /// Put `text` on this device's clipboard (`copy`).
    case copy(String)
    /// Show the session (`session.create` made it, `session.open` found or made it).
    case show(SessionID)
    /// `session.create` with a git remote matching several of the panel host's projects (the person picks one), or none
    /// (the client offers to add one, #1411). The pick goes back as `panel.act` `.pick(token:project:)` with the same key.
    case pickProject(token: String, remote: String, projects: [ProjectID])
}

extension PanelClientEffect: Codable {
    private enum CodingKeys: String, CodingKey { case kind, text, sessionID, token, remote, projects }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "copy": self = .copy(try container.decode(String.self, forKey: .text))
        case "show": self = .show(try container.decode(SessionID.self, forKey: .sessionID))
        case "pickProject":
            self = .pickProject(
                token: try container.decode(String.self, forKey: .token), remote: try container.decode(String.self, forKey: .remote),
                projects: container.decodeLossyList(ProjectID.self, forKey: .projects) ?? [])
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown panel effect \(kind)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .copy(let text):
            try container.encode("copy", forKey: .kind)
            try container.encode(text, forKey: .text)
        case .show(let session):
            try container.encode("show", forKey: .kind)
            try container.encode(session, forKey: .sessionID)
        case .pickProject(let token, let remote, let projects):
            try container.encode("pickProject", forKey: .kind)
            try container.encode(token, forKey: .token)
            try container.encode(remote, forKey: .remote)
            try container.encode(projects, forKey: .projects)
        }
    }
}

extension KeyedDecodingContainer {
    /// `PanelView.acts`, tolerantly: entries that don't decode are dropped; nil when absent, not an object, or empty.
    func decodeLossyActs(forKey key: Key) -> [String: PanelActState]? {
        guard let raw = try? decodeIfPresent([String: LossyElement<PanelActState>].self, forKey: key) else { return nil }
        let kept = raw.compactMapValues(\.value)
        return kept.isEmpty ? nil : kept
    }
}
