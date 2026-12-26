import Foundation

/// How serious an `AgentNotice` is. Added in 47.
public enum AgentNoticeLevel: String, Codable, Hashable, Sendable {
    case info, warning, error

    /// Maps a provider's level string: `"warning"`/`"warn"` → warning, `"error"` → error, nil or anything else → info.
    public init(provider raw: String?) {
        switch raw?.lowercased() {
        case "warning", "warn": self = .warning
        case "error": self = .error
        default: self = .info
        }
    }

    /// An unknown string (Claude's `notice`, a future value) decodes as `.info`; a non-string fails the decode, which the
    /// enclosing event or item turns into `.unrecognized`.
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .info
    }
}

/// An informational, warning, or error line from the agent CLI that isn't conversation content (Claude's
/// `system/informational`, Codex's `warning`). Shown in the transcript as a notice. Added in 47.
public struct AgentNotice: Codable, Hashable, Sendable {
    /// The provider's id for the line (Claude's `uuid`), if it has one.
    public var id: String?
    public var level: AgentNoticeLevel
    public var text: String
    /// When the provider wrote the line, if it says.
    public var sentAt: Date?
    /// The tool call this notice is about (108, #812: Claude's auto mode denying it); clients show it on that tool's row,
    /// or as a notice row when no tool matches. Nil = about no tool, or an older daemon; malformed or empty decodes nil.
    public var toolUseID: String?
    /// Work that landed or came back from the merge queue (241, #1607): clients draw a card instead of `text`, which says the
    /// same in a line for older ones. Malformed decodes nil.
    public var landing: LandingSummary?

    public init(id: String? = nil, level: AgentNoticeLevel, text: String, sentAt: Date? = nil, toolUseID: String? = nil, landing: LandingSummary? = nil) {
        self.id = id
        self.level = level
        self.text = text
        self.sentAt = sentAt
        self.toolUseID = toolUseID
        self.landing = landing
    }

    private enum CodingKeys: String, CodingKey {
        case id, level, text, sentAt, toolUseID, landing
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        level = try container.decode(AgentNoticeLevel.self, forKey: .level)
        text = try container.decode(String.self, forKey: .text)
        sentAt = try container.decodeIfPresent(Date.self, forKey: .sentAt)
        toolUseID = (try? container.decodeIfPresent(String.self, forKey: .toolUseID)).flatMap { $0.isEmpty ? nil : $0 }
        landing = (try? container.decodeIfPresent(LandingSummary.self, forKey: .landing)) ?? nil
    }
}
