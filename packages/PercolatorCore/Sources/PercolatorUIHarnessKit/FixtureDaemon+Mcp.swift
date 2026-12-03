import Foundation
import PercolatorProtocol

extension FixtureDaemon {
    /// The `percolator` MCP server's environment from `session`'s agent config under `<home>/tmp/mcp`, polled until it is
    /// there (the agent writes it as it launches). A zero `timeout` looks once.
    func mcpEnvironment(for session: SessionID, timeout: Duration) async throws -> [String: String] {
        let directory = home.appending(path: "tmp/mcp", directoryHint: .isDirectory)
        let deadline = ContinuousClock.now + timeout
        while true {
            if let env = Self.mcpEnvironment(in: directory, session: session) { return env }
            guard ContinuousClock.now < deadline else {
                throw FixtureError.unexpectedResponse("no agent MCP config for \(session) in \(directory.path) (does the spec run a fakeClaudeTurn?)")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// The first config (by name) whose `PERCOLATOR_MCP_SESSION` is `session`: other sessions' agents have their own.
    static func mcpEnvironment(in directory: URL, session: SessionID) -> [String: String]? {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files.sorted(by: { $0.path < $1.path }) where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let servers = root["mcpServers"] as? [String: Any], let server = servers["percolator"] as? [String: Any],
                  let env = server["env"] as? [String: String],
                  env["PERCOLATOR_MCP_SESSION"].flatMap(SessionID.init(string:)) == session else { continue }
            return env
        }
        return nil
    }
}
