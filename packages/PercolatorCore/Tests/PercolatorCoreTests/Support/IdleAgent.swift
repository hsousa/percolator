import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

struct Idle {
    let session: Session
    let agent: AgentID
    let claudeID: String
}

/// A root session whose agent has had one turn (so it has a Claude id), whose transcript file exists, empty, and whose
/// process is gone.
func idleAgent(_ f: ManagerFixture) async throws -> Idle {
    let session = try await f.rootSession()
    let agent = session.agents[0].id
    try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
    var events = f.hub.subscribe().makeAsyncIterator()
    try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
    _ = await events.statuses(of: session.id, from: .idle, until: .idle)
    let claudeID = try #require(await f.store.session(session.id)?.agents[0].conversationID)
    let transcript = f.transcriptURL(for: claudeID)
    try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: transcript)
    // The idle process goes away, as it would after its idle timeout: the next prompt launches (and resumes) a new one.
    await f.agents.stop([agent])
    return Idle(session: session, agent: agent, claudeID: claudeID)
}
