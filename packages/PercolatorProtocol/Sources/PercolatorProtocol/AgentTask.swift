import Foundation

/// A subagent or background command one agent's Claude process runs, as the daemon tracks it from Claude's `task_*` events.
/// Added in 24. Identity is `key` (`id` plus `runID`): Claude may reuse a task id in another run. The path of a command's
/// output file is daemon-side only and is not part of this model.
public struct AgentTask: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case subagent, command
        /// A kind from a newer peer decodes as a command.
        public init(from decoder: any Decoder) throws {
            self = (try? decoder.singleValueContainer().decode(String.self)).flatMap(Kind.init(rawValue:)) ?? .command
        }
    }

    public enum Status: String, Codable, Hashable, Sendable {
        case running, completed, failed, stopped
        /// A status from a newer peer decodes as failed (`AgentTask.rawStatus` keeps the word).
        public init(from decoder: any Decoder) throws {
            self = (try? decoder.singleValueContainer().decode(String.self)).flatMap(Status.init(rawValue:)) ?? .failed
        }
    }

    public struct Usage: Codable, Hashable, Sendable {
        public var tokens: Int?
        public var toolUses: Int?
        public var durationMs: Int?

        public init(tokens: Int? = nil, toolUses: Int? = nil, durationMs: Int? = nil) {
            self.tokens = tokens
            self.toolUses = toolUses
            self.durationMs = durationMs
        }
    }

    public static let maxTitleLength = 500
    public static let maxPromptLength = 8_000
    public static let maxSummaryLength = 2_000
    public static let maxNameLength = 200
    public static let maxRawStatusLength = 64

    public var id: String
    public var runID: String?
    public var kind: Kind
    public var toolUseID: String?
    public var title: String
    public var status: Status
    public var rawStatus: String?
    public var startedAt: Date
    public var endedAt: Date?
    public var subagentType: String?
    public var prompt: String?
    public var usage: Usage?
    public var lastTool: String?
    public var summary: String?

    public var key: String { runID.map { "\(id)#\($0)" } ?? id }
    public var isRunning: Bool { status == .running }

    public init(
        id: String, runID: String? = nil, kind: Kind, toolUseID: String? = nil, title: String, status: Status = .running,
        rawStatus: String? = nil, startedAt: Date, endedAt: Date? = nil, subagentType: String? = nil, prompt: String? = nil,
        usage: Usage? = nil, lastTool: String? = nil, summary: String? = nil
    ) {
        self.id = id
        self.runID = runID
        self.kind = kind
        self.toolUseID = toolUseID
        self.title = title
        self.status = status
        self.rawStatus = rawStatus
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.subagentType = subagentType
        self.prompt = prompt
        self.usage = usage
        self.lastTool = lastTool
        self.summary = summary
    }

    private enum CodingKeys: String, CodingKey {
        case id, runID, kind, toolUseID, title, status, rawStatus, startedAt, endedAt, subagentType, prompt, usage, lastTool, summary
    }

    /// Tolerant: only `id`, `kind`, `title` and `startedAt` are required; a status this build doesn't know is `failed`
    /// with the word kept in `rawStatus`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        runID = try container.decodeIfPresent(String.self, forKey: .runID)
        kind = try container.decode(Kind.self, forKey: .kind)
        toolUseID = try container.decodeIfPresent(String.self, forKey: .toolUseID)
        title = try container.decode(String.self, forKey: .title)
        // A missing or non-string status is `failed` like an unknown word, with no word to keep.
        let raw = try? container.decodeIfPresent(String.self, forKey: .status)
        if let raw, Status(rawValue: raw) == nil {
            status = .failed
            rawStatus = raw
        } else {
            status = raw.flatMap(Status.init(rawValue:)) ?? .failed
            rawStatus = try? container.decodeIfPresent(String.self, forKey: .rawStatus)
        }
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Date.self, forKey: .endedAt)
        subagentType = try container.decodeIfPresent(String.self, forKey: .subagentType)
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
        usage = try container.decodeIfPresent(Usage.self, forKey: .usage)
        lastTool = try container.decodeIfPresent(String.self, forKey: .lastTool)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
    }

    /// This task with every string cut to its limit (identity strings to `maxNameLength`); cutting twice changes nothing.
    public func capped() -> AgentTask {
        var task = self
        task.id = Self.cut(id, Self.maxNameLength)
        task.runID = runID.map { Self.cut($0, Self.maxNameLength) }
        task.toolUseID = toolUseID.map { Self.cut($0, Self.maxNameLength) }
        task.title = Self.cut(title, Self.maxTitleLength)
        task.rawStatus = rawStatus.map { Self.cut($0, Self.maxRawStatusLength) }
        task.subagentType = subagentType.map { Self.cut($0, Self.maxNameLength) }
        task.prompt = prompt.map { Self.cut($0, Self.maxPromptLength) }
        task.lastTool = lastTool.map { Self.cut($0, Self.maxNameLength) }
        task.summary = summary.map { Self.cut($0, Self.maxSummaryLength) }
        return task
    }

    private static func cut(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}
