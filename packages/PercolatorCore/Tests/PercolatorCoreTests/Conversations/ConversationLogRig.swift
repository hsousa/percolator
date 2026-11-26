import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import PercolatorStore
import Synchronization

/// A conversation log on a temp database, its recorder feeding `hub`, every agent owned by one session of one project.
/// Warnings the log publishes are kept in `warnings` (and published, as in the daemon).
struct ConversationLogRig {
    static let host = HostID(rawValue: "test")
    static let session = SessionID(host: host, local: "s1")
    static let project = ProjectID(host: host, local: "p1")

    let temp: TempDir
    let paths: PercolatorPaths
    let log: ConversationLog
    let hub: ConversationHub
    let warnings = Warnings()

    final class Warnings: Sendable {
        private let seen = Mutex<[(AgentID, AgentNotice)]>([])
        func append(_ warning: (AgentID, AgentNotice)) { seen.withLock { $0.append(warning) } }
        var all: [(AgentID, AgentNotice)] { seen.withLock { $0 } }
    }

    /// `owners` overrides who owns an agent (nil answer = unknown agent); `providerID` is the provider id it reports.
    init(
        temp: TempDir? = nil, providerID: String? = "claude-session-1",
        owners: (@Sendable (AgentID) -> ConversationOwner?)? = nil, log made: ((PercolatorPaths) -> ConversationLog)? = nil
    ) async throws {
        let temp = try temp ?? TempDir()
        self.temp = temp
        paths = PercolatorPaths(root: temp.url)
        let lookup: ConversationLog.OwnerLookup = { agent in
            let owner = owners.map { $0(agent) } ?? ConversationOwner(
                agentID: agent.description, sessionID: Self.session.description, projectID: Self.project.description, provider: "claude"
            )
            return owner.map { ($0, providerID) }
        }
        log = made?(paths) ?? ConversationLog.open(paths: paths, owner: lookup, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        hub = ConversationHub(recorder: log.recorder)
        let warnings = warnings
        await log.start { [hub] agent, notice in
            warnings.append((agent, notice))
            hub.publish(.notice(notice), for: agent)
        }
    }

    func publish(_ events: [AgentEvent], for agent: AgentID) {
        for event in events { hub.publish(event, for: agent) }
    }

    /// The agent's stored conversations, rebuilt.
    func stored(_ agent: AgentID) async -> [Conversation] {
        await log.conversations(of: agent).map(\.conversation)
    }

    /// `items` as a client sees them (a wire round trip: dates cut to ms), so a live fold and a rebuild compare.
    static func wire(_ items: [ConversationItem]) throws -> [ConversationItem] {
        try PercolatorJSON.decoder().decode([ConversationItem].self, from: PercolatorJSON.encoder().encode(items))
    }

    static func wire(_ results: [String: ToolResult]) throws -> [String: ToolResult] {
        try PercolatorJSON.decoder().decode([String: ToolResult].self, from: PercolatorJSON.encoder().encode(results))
    }

    /// The fixture's provider events (permission requests as `permissionRequested`, the rest dropped), in order.
    static func events(fixture name: String) throws -> [AgentEvent] {
        try ClaudeFixtures.decode(name).compactMap { output in
            switch output {
            case .event(let event): event
            case .permission(let request, _): .permissionRequested(request)
            default: nil
            }
        }
    }
}
