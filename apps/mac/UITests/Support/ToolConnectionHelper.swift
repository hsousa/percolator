import Foundation
import PercolatorClient
import PercolatorProtocol

/// An agent's tool connection to a harness daemon (#321), the way `percolator-mcp` makes it: a `.tool` hello with the
/// token the daemon minted for a running agent. The token is read from the MCP config file the daemon wrote for that
/// agent's launch (`<home>/tmp/mcp/<agent>-<hex>.json`, `mcpServers.percolator.env`), which lives while the agent's
/// process does: so the test's fake `claude` must stay up (`installRecordedFakeClaude` idles after its turn) and have
/// been prompted once. Nothing here bypasses the daemon's token check.
final class ToolConnectionHelper: @unchecked Sendable {
    /// What one tool request came to.
    enum Outcome: Sendable, Equatable {
        /// `browser.open` answered with a tab.
        case opened
        /// The daemon refused it (`siteDenied`, `approvalRequired`, ...).
        case refused(ProtocolError.Code)
        /// Anything else (connection lost, unexpected answer).
        case failed(String)
    }

    let client: DaemonClient

    private init(client: DaemonClient) { self.client = client }

    /// Waits for the agent's MCP config file under `home` and connects with its token.
    static func connect(home: URL, timeout: Duration = .seconds(30)) async throws -> ToolConnectionHelper {
        let env = try await waitForEnvironment(home: home, timeout: timeout)
        guard let socket = env["PERCOLATOR_MCP_SOCKET"], let token = env["PERCOLATOR_MCP_TOKEN"] else {
            throw HarnessError.timedOut("an MCP config naming a socket and a token (found \(env.keys.sorted()))")
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: socket), clientKind: .tool, token: token)
        return ToolConnectionHelper(client: client)
    }

    private static func waitForEnvironment(home: URL, timeout: Duration) async throws -> [String: String] {
        let directory = home.appending(path: "tmp/mcp", directoryHint: .isDirectory)
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "json" {
                if let data = try? Data(contentsOf: file),
                   let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let servers = root["mcpServers"] as? [String: Any], let server = servers["percolator"] as? [String: Any],
                   let env = server["env"] as? [String: String] { return env }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw HarnessError.timedOut("the agent's MCP config in \(directory.path) (is its fake claude running?)")
    }

    /// `browser.open` of `url` in `session`, as the agent. Returns once the daemon answers: for a site the project hasn't
    /// decided on, that is after the person's answer (or the daemon's prompt timeout), so start it unstructured.
    func open(session: SessionID, url: String) -> Task<Outcome, Never> {
        Task { [client] in
            do {
                switch try await client.request(.browserOpen(BrowserOpenParams(sessionID: session, url: url))) {
                case .browserTab: return .opened
                case .failure(let error): return .refused(error.code)
                case let other: return .failed("unexpected \(other)")
                }
            } catch {
                return .failed(String(describing: error))
            }
        }
    }

    /// Any request as the agent; the daemon's answer (a refusal comes back as `.failure`).
    func send(_ request: Request) async throws -> Response { try await client.request(request) }

    func close() async { await client.close() }
}
