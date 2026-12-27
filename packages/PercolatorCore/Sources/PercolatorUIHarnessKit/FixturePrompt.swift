import Foundation
import PercolatorClient
import PercolatorProtocol

/// `POST /daemons/<id>/prompt` body (#438): `text` to the session's first agent (added when it has none: a
/// project's workspace, #1636), as a plain local client. A session that
/// never ran a turn starts the fake `claude` on it (`FixtureSpec.FakeTurn.prompt` picks the turn).
public struct FixturePrompt: Codable, Equatable, Sendable {
    /// Host-qualified (`host:local`), as `FixtureInfo.sessions`.
    public var session: String
    public var text: String

    public init(session: String, text: String) {
        self.session = session
        self.text = text
    }

    /// Why it can't be sent, nil when it can.
    var problem: String? {
        guard SessionID(string: session) != nil else { return "session: a host-qualified id (host:local)" }
        guard !text.isEmpty else { return "text: required" }
        return nil
    }
}

extension FixtureDaemon {
    /// Sends the prompt; returns once the daemon accepted it (the turn runs on).
    func prompt(_ prompt: FixturePrompt) async throws {
        guard let id = SessionID(string: prompt.session) else { throw FixtureError.unexpectedResponse("session \(prompt.session)") }
        let (client, welcome) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        do {
            guard let session = welcome.snapshot.sessions.first(where: { $0.id == id }) else {
                throw FixtureError.unexpectedResponse("no session \(prompt.session)")
            }
            if let agent = session.agents.first {
                try await client.prompt(prompt.text, to: agent.id)
            } else if case .failure(let error) = try await client.request(.agentCreate(AgentCreateParams(sessionID: id, prompt: prompt.text))) {
                throw error
            }
            await client.close()
        } catch {
            await client.close()
            throw error
        }
    }
}
