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
        let env = try await mcpEnvironment(for: parent, timeout: .seconds(30))
        guard let socket = env["PERCOLATOR_MCP_SOCKET"], let token = env["PERCOLATOR_MCP_TOKEN"] else {
            throw FixtureError.unexpectedResponse("the parent agent's MCP config")
        }
        let (tool, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: socket), clientKind: .tool, token: token)
        let response: Response
        do {
            response = try await tool.request(.sessionSpawn(SessionSpawnParams(sessionID: parent, prompt: FixtureSpec.FakeTurn.text.prompt)))
            await tool.close()
        } catch {
            await tool.close()
            throw error
        }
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
}
