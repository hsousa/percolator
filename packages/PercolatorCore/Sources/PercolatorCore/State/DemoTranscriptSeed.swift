import Foundation
import PercolatorProtocol

/// The transcript gallery: a project of the demo home (`scripts/demo-sidebar.sh`) holding a session per
/// `TranscriptGallerySamples` sample (Protocol: the UI's row gallery reads the same events), for looking at the
/// transcript's design in the dev app. Nothing runs. A new `TranscriptRow` kind or state adds its events there.
enum DemoTranscriptSeed {
    static let projectName = "transcript gallery"

    /// Adds the gallery's project and sessions to `store` and publishes their transcripts to `hub`; a session already
    /// there (a restart of the same home) keeps what it has.
    static func apply(to store: StateStore, hub: ConversationHub, host: HostID, folder: String, now: Date = Date()) async throws {
        let id = ProjectID(host: host, local: "demo-gallery")
        let path = "\(folder)/\(projectName)"
        let project = try await store.addProject(at: path) {
            Project(id: id, name: projectName, path: path, isGitRepository: false, createdAt: now)
        }
        for (index, sample) in TranscriptGallerySamples.samples(now: now).enumerated() {
            let sessionID = SessionID(host: host, local: "demo-gallery-\(index)")
            guard await store.session(sessionID) == nil else { continue }
            let agentID = AgentID(host: host, local: "\(sessionID.local)-agent")
            var agent = Agent(
                id: agentID, conversationID: "demo-gallery-\(index)", previousConversationIDs: [],
                turn: sample.status == .running ? .running : sample.status == .waiting ? .waiting : nil,
                turnStartedAt: sample.status == .running ? now.addingTimeInterval(-95) : nil
            )
            agent.lastExit = sample.lastExit
            if let kind = sample.pending {
                agent.pendingRequest = PendingRequestSummary(
                    requestID: TranscriptGallerySamples.requestID, kind: kind, tool: kind == .approval ? "Bash" : "AskUserQuestion", detail: nil
                )
            }
            try await store.insert(Session(
                id: sessionID, projectID: project.id, name: sample.name, workspace: .root, status: sample.status, agents: [agent],
                createdAt: now.addingTimeInterval(Double(index) - 3600), lastActivityAt: now.addingTimeInterval(Double(-index)),
                unread: false
            ))
            for event in sample.events { hub.publish(event, for: agentID) }
        }
    }
}
