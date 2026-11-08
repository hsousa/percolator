import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Agent terminals get their program from the provider (`AgentSupervisor.terminalCommand` → `AgentProvider.terminalProgram`),
/// and `TerminalSupervisor` drops that program's `strippedVariables` from the shell's environment at each of its three
/// launch sites: the hand-off, a restart and a restore. The shell environment here carries Claude's nesting markers.
@Suite(.timeLimit(.minutes(1))) struct AgentTerminalEnvironmentTests {
    static let nestedMarker = "nested-claudecode-marker"
    static let entrypointMarker = "nested-entrypoint-marker"
    static let agentMark = "agent-env-applied"

    static let shellEnvironment: @Sendable () async -> [String: String] = {
        [
            "PATH": "/usr/bin:/bin", "HOME": FileManager.default.temporaryDirectory.path,
            "CLAUDECODE": nestedMarker, "CLAUDE_CODE_ENTRYPOINT": entrypointMarker
        ]
    }

    /// A fixture whose terminals see `shellEnvironment`, with `agent.env` setting `AGENT_MARK`.
    static func fixture() async throws -> ManagerFixture {
        let f = try await ManagerFixture.make(terminalEnvironment: shellEnvironment)
        let json = #"""
        {"claude": {"binaryPath": "\#(f.fake.executable.path)"},
         "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(f.claudeHome.path)"},
         "agent": {"env": {"AGENT_MARK": "\#(agentMark)"}}}
        """#
        try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        return f
    }

    static func watch(_ terminals: TerminalSupervisor, _ id: TerminalID) async throws -> TerminalProbe {
        let attachment = try await terminals.attach(id)
        let probe = TerminalProbe()
        probe.sink(attachment.replay)
        let subscriber = attachment.subscriber
        Task {
            await subscriber.drain { delivery in
                if case let .bytes(_, data) = delivery { probe.sink(data) }
            }
            probe.finish()
        }
        return probe
    }

    /// Asks the fake TUI (or shell) in `id` for the markers and `AGENT_MARK`, and returns what it printed.
    static func printedEnvironment(_ terminals: TerminalSupervisor, _ id: TerminalID, until expected: String) async throws -> String {
        let probe = try await watch(terminals, id)
        for name in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "AGENT_MARK"] {
            #expect(await TerminalProbe.eventually { await terminals.write(Data("env \(name)\n".utf8), to: id) })
        }
        // The lines are answered in order, so once `expected` (the last answer) shows, the markers' answers have too.
        #expect(await probe.waitFor(expected))
        return probe.transcript
    }

    static func expectStripped(_ output: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!output.contains(nestedMarker), sourceLocation: sourceLocation)
        #expect(!output.contains(entrypointMarker), sourceLocation: sourceLocation)
        #expect(output.contains(agentMark), sourceLocation: sourceLocation)
    }

    @Test(.timeLimit(.minutes(1)))
    func aHandoffTerminalDropsTheProvidersStrippedVariables() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        // The control: a plain terminal in the same session keeps the shell's markers.
        let plain = try await f.manager.openTerminal(TerminalOpenParams(sessionID: idle.session.id, preset: nil, cols: 80, rows: 24))
        let plainOutput = try await Self.printedEnvironment(f.terminals, plain.id, until: Self.entrypointMarker)
        #expect(plainOutput.contains(Self.nestedMarker))

        let info = try await handOff(f, idle.agent)
        Self.expectStripped(try await Self.printedEnvironment(f.terminals, info.id, until: Self.agentMark))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestartedHandoffTerminalDropsTheProvidersStrippedVariables() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        // What `SessionManager.installTerminalHooks` installs, without its exit handler (which would end the hand-off).
        await f.terminals.setAgentCommandProvider { [agents = f.agents] agentID, session, project in
            guard let agent = session.agents.first(where: { $0.id == agentID }) else {
                throw ProtocolError(code: .notFound, message: "No such agent")
            }
            return try await agents.terminalCommand(for: agent, in: session, project: project)
        }
        #expect(await TerminalProbe.eventually { await f.terminals.write(Data("exit 0\n".utf8), to: info.id) })
        #expect(await TerminalProbe.eventually { await f.store.session(idle.session.id)?.terminals.first?.state == .exited })

        let restarted = try await f.manager.restartTerminal(TerminalRestartParams(terminalID: info.id, cols: 80, rows: 24))
        #expect(restarted.state == .running)
        Self.expectStripped(try await Self.printedEnvironment(f.terminals, info.id, until: Self.agentMark))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestoredHandoffTerminalDropsTheProvidersStrippedVariables() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)

        let next = await restartDaemon(f, environment: Self.shellEnvironment)
        defer { Task { await next.terminals.shutdown() } }
        let terminal = try #require(await f.store.session(idle.session.id)?.terminals.first)
        #expect(terminal.id == info.id && terminal.state == .running && terminal.restoredAt != nil)
        Self.expectStripped(try await Self.printedEnvironment(next.terminals, info.id, until: Self.agentMark))
    }
}
