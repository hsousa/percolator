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
    /// The tab the click opened, or showed again (264, #1695): the clicking window takes the person to it. Nil when it opened
    /// none, or from an older daemon.
    public var openedTab: Surface?

    public init(effect: PanelClientEffect? = nil, openedTab: Surface? = nil) {
        self.effect = effect
        self.openedTab = openedTab
    }

    private enum CodingKeys: String, CodingKey { case effect, openedTab }

    /// Tolerant: an effect this build doesn't know, or a malformed tab, reads nil (nothing to do).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        effect = container.lossy(forKey: .effect)
        openedTab = container.lossy(forKey: .openedTab)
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
    /// `composer.insert` (208, #1425): put this into the agent's composer draft on the clicking device, never sent.
    case insert(PanelComposerInsert)
    /// `settings.open` (233, #1568): show the clicked tab's panel settings sheet. Nothing is written.
    case settings
}

/// What `composer.insert` puts into an agent's composer draft: `text`, or one stored `attachment` (a session file the
/// daemon copied into the agent's store, unsent) as a chip. Exactly one of the two; anything else doesn't decode.
public struct PanelComposerInsert: Hashable, Sendable {
    public var agentID: AgentID
    public var content: Content

    public enum Content: Hashable, Sendable {
        case text(String)
        case attachment(AttachmentInfo)
    }

    public init(agentID: AgentID, content: Content) {
        self.agentID = agentID
        self.content = content
    }
}

extension PanelComposerInsert: Codable {
    private enum CodingKeys: String, CodingKey { case agentID, text, attachment }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = try container.decode(AgentID.self, forKey: .agentID)
        let text = try container.decodeIfPresent(String.self, forKey: .text)
        let attachment = try container.decodeIfPresent(AttachmentInfo.self, forKey: .attachment)
        switch (text, attachment) {
        case (let text?, nil): content = .text(text)
        case (nil, let attachment?): content = .attachment(attachment)
        default:
            throw DecodingError.dataCorruptedError(forKey: .text, in: container, debugDescription: "An insert needs one of text or attachment")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(agentID, forKey: .agentID)
        switch content {
        case .text(let text): try container.encode(text, forKey: .text)
        case .attachment(let info): try container.encode(info, forKey: .attachment)
        }
    }
}

extension PanelClientEffect: Codable {
    private enum CodingKeys: String, CodingKey { case kind, text, sessionID, token, remote, projects, insert }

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
        case "insert": self = .insert(try container.decode(PanelComposerInsert.self, forKey: .insert))
        case "settings": self = .settings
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
        case .insert(let insert):
            try container.encode("insert", forKey: .kind)
            try container.encode(insert, forKey: .insert)
        case .settings:
            try container.encode("settings", forKey: .kind)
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
