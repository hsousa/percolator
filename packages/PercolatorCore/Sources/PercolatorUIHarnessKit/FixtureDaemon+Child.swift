import Foundation
import PercolatorClient
import PercolatorProtocol

extension FixtureDaemon {
    /// The fixture's config: as `configJSON`, and with a spec `child` (#1270) children start unasked
    /// (`sessions.planApproval`), as the demo's.
    static func fixtureConfig(claude: String, spawnsChild: Bool) throws -> Data {
        guard spawnsChild else { return Data(configJSON(claude: claude).utf8) }
        guard var config = try JSONSerialization.jsonObject(with: Data(configJSON(claude: claude).utf8)) as? [String: Any] else {
            throw FixtureError.unexpectedResponse("config")
        }
        config["sessions"] = ["planApproval": "allow"]
        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
    }

    /// `FixtureSpec.child` (#1270): `parent`'s agent spawns it (its own tool connection and token, as the `percolator`
    /// MCP server would) with the `.text` turn, it is renamed, its turn runs to its end, then its changed files are left
    /// uncommitted in its worktree. Returns its id.
    func spawnChild(_ child: FixtureSpec.Child, of parent: SessionID) async throws -> SessionID {
        let response = try await sendAsAgent(
            of: parent, .sessionSpawn(SessionSpawnParams(sessionID: parent, prompt: FixtureSpec.FakeTurn.text.prompt)))
        guard case let .sessionCreated(created) = response else {
            throw FixtureError.unexpectedResponse("session.spawn \(child.name): \(response)")
        }
        if let error = created.promptError { throw error }
        let id = created.session.id
        try await withClient { client in
            if case .failure(let error) = try await client.request(.sessionRename(SessionRenameParams(sessionID: id, name: child.name))) {
                throw error
            }
        }
        try await waitUntilAsking(id, waits: false)
        guard case .worktree(let path, _, _, _) = created.session.workspace else {
            throw FixtureError.unexpectedResponse("session.spawn \(child.name): not in a worktree")
        }
        try Self.leaveChanged(child.changedFiles, in: URL(fileURLWithPath: path))
        return id
    }

    /// `FixtureSpec.projectRequest` (#1732): `session`'s agent asks; its card waits in the session's chat.
    func requestProject(_ ask: FixtureSpec.ProjectAsk, in session: SessionID, repos: URL) async throws {
        let kind: ProjectRequest.Kind = ask.url != nil ? .clone : ask.folder != nil ? .folder : .create
        let response = try await sendAsAgent(of: session, .sessionRequestProject(ProjectRequestParams(
            sessionID: session, kind: kind, path: ask.folder.map { repos.appending(path: $0).path }, url: ask.url, name: ask.name,
            reason: ask.reason)))
        guard case .projectRequested(let requested) = response, requested.requestID != nil else {
            throw FixtureError.unexpectedResponse("session.requestProject: \(response)")
        }
    }

    /// One request on `session`'s agent's own tool connection and token, as the `percolator` MCP server would send it.
    private func sendAsAgent(of session: SessionID, _ request: Request) async throws -> Response {
        let env = try await mcpEnvironment(for: session, timeout: .seconds(30))
        guard let socket = env["PERCOLATOR_MCP_SOCKET"], let token = env["PERCOLATOR_MCP_TOKEN"] else {
            throw FixtureError.unexpectedResponse("the agent's MCP config")
        }
        let (tool, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: socket), clientKind: .tool, token: token)
        do {
            let response = try await tool.request(request)
            await tool.close()
            return response
        } catch {
            await tool.close()
            throw error
        }
    }
}
