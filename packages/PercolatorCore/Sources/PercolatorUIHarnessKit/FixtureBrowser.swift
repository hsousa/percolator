import Foundation
import PercolatorClient
import PercolatorProtocol

/// `POST /daemons/<id>/browser-open` body (#559): the session's agent opens `url`, as the agent (its tool connection).
public struct FixtureBrowserOpen: Codable, Equatable, Sendable {
    /// Host-qualified (`host:local`), as `FixtureInfo.sessions`.
    public var session: String
    public var url: String

    public init(session: String, url: String) {
        self.session = session
        self.url = url
    }

    /// Why it can't be sent, nil when it can.
    var problem: String? {
        guard SessionID(string: session) != nil else { return "session: a host-qualified id (host:local)" }
        guard !url.isEmpty else { return "url: required" }
        return nil
    }
}

/// The daemon's answer to the agent's open, once the person answered its prompt (or it needed none).
public struct FixtureBrowserOutcome: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A tab opened.
        case opened
        /// Refused: `code` names the `ProtocolError.Code` (`siteDenied`, ...).
        case refused
    }

    public var outcome: Kind
    public var code: String?
    /// The refusal's message (why a timeout and a cancellation, both `approvalRequired`, differ).
    public var message: String?

    public init(outcome: Kind, code: String? = nil, message: String? = nil) {
        self.outcome = outcome
        self.code = code
        self.message = message
    }
}

extension FixtureDaemon {
    /// `browser.open` as the session's agent: a `.tool` connection with the token the daemon minted for the agent's
    /// launch, read from the MCP config it wrote for that session (`<home>/tmp/mcp/*.json`; lives while the fake `claude`
    /// runs, so the spec needs a `fakeClaudeTurn`). Nothing bypasses the daemon's token check. Returns once the daemon answers: after
    /// the person's answer for a site the project hasn't decided on.
    func browserOpen(_ open: FixtureBrowserOpen, timeout: Duration = .seconds(30)) async throws -> FixtureBrowserOutcome {
        guard let session = SessionID(string: open.session) else { throw FixtureError.unexpectedResponse("session \(open.session)") }
        let env = try await mcpEnvironment(for: session, timeout: timeout)
        guard let socket = env["PERCOLATOR_MCP_SOCKET"], let token = env["PERCOLATOR_MCP_TOKEN"] else {
            throw FixtureError.unexpectedResponse("the agent's MCP config (no socket or token: \(env.keys.sorted()))")
        }
        let (client, _) = try await DaemonClient.connect(
            socketPath: URL(fileURLWithPath: socket), clientKind: .tool, token: token)
        do {
            let response = try await client.request(.browserOpen(BrowserOpenParams(sessionID: session, url: open.url)))
            await client.close()
            switch response {
            case .browserTab: return FixtureBrowserOutcome(outcome: .opened)
            case .failure(let error): return FixtureBrowserOutcome(outcome: .refused, code: error.code.rawValue, message: error.message)
            default: throw FixtureError.unexpectedResponse("browser.open")
            }
        } catch {
            await client.close()
            throw error
        }
    }

    /// The `percolator` MCP server's environment from `session`'s agent config under `<home>/tmp/mcp`, polled until it is
    /// there (the agent writes it as it launches). A zero `timeout` looks once.
    private func mcpEnvironment(for session: SessionID, timeout: Duration) async throws -> [String: String] {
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
