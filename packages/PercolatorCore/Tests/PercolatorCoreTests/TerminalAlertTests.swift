import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// What a supervisor's terminal alert handler received, in order.
private final class Alerts: Sendable {
    struct Alert: Equatable {
        let session: SessionID
        let terminal: TerminalID
        let title: String?
        let body: String
    }

    let items = Mutex<[Alert]>([])

    var all: [Alert] { items.withLock { $0 } }

    func install(on supervisor: TerminalSupervisor) {
        supervisor.setTerminalAlertHandler { [self] session, terminal, title, body in
            items.withLock { $0.append(Alert(session: session, terminal: terminal, title: title, body: body)) }
        }
    }
}

/// Feeds an attachment's replay and live bytes into a probe.
private func watch(_ attachment: TerminalAttachment) -> TerminalProbe {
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

private func send(_ supervisor: TerminalSupervisor, _ id: TerminalID, _ command: String) async {
    #expect(await supervisor.write(Data((command + "\n").utf8), to: id))
}

/// OSC 9/777 detection in daemon-owned terminals (#194): the supervisor's per-launch tap.
@Suite(.timeLimit(.minutes(1))) struct TerminalAlertTests {
    @Test func aProgramsOSCRaisesOneSanitizedAlertAndTheBytesStillReachTheTerminal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let alerts = Alerts()
        alerts.install(on: f.terminals)
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let probe = watch(try await f.terminals.attach(info.id))
        await probe.waitFor("READY")
        // `\033]777;notify;Build;all\x01 green\a`, then a second one inside the 5 s window (dropped).
        await send(f.terminals, info.id, #"printf \033]777;notify;Build\342\200\256;all\001 green\aAFTER\033]9;too soon\a"#)
        await probe.waitFor("AFTER")
        #expect(await TerminalProbe.eventually { alerts.all.count == 1 })
        #expect(alerts.all == [Alerts.Alert(session: session.id, terminal: info.id, title: "Build", body: "all green")])
        // The raw sequence is still in the terminal's output (the client's emulator gets it unchanged).
        #expect(probe.transcript.contains("\u{1B}]777;notify;"))
        await f.terminals.shutdown()
    }

    @Test func anAgentsTerminalRaisesNoAlertButAPlainShellStillDoes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let alerts = Alerts()
        alerts.install(on: f.terminals)
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        // An agent CLI printing OSC 9 itself: the daemon's own waiting/finished notification covers the session.
        let program = TerminalProgram(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", #"printf '\033]9;from agent\a'; echo AGENTDONE; sleep 30"#],
            strippedVariables: []
        )
        let handoff = try await f.terminals.openHandoff(
            agent: session.agents[0].id, program: program, cols: 80, rows: 24, session: session, project: project
        )
        let agentProbe = watch(try await f.terminals.attach(handoff.id))
        await agentProbe.waitFor("AGENTDONE")
        try await Task.sleep(for: .milliseconds(300))
        #expect(alerts.all.isEmpty)

        let shell = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let probe = watch(try await f.terminals.attach(shell.id))
        await probe.waitFor("READY")
        await send(f.terminals, shell.id, #"printf \033]9;from shell\aSHELLDONE"#)
        await probe.waitFor("SHELLDONE")
        #expect(await TerminalProbe.eventually { alerts.all.count == 1 })
        #expect(alerts.all.first?.terminal == shell.id)
        #expect(alerts.all.first?.body == "from shell")
        await f.terminals.shutdown()
    }

    @Test func aRestartedShellStartsFromAFreshScanner() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let alerts = Alerts()
        alerts.install(on: f.terminals)
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let first = watch(try await f.terminals.attach(info.id))
        await first.waitFor("READY")
        // Left unterminated when the shell exits.
        await send(f.terminals, info.id, #"printf \033]9;partial"#)
        await send(f.terminals, info.id, "exit 0")
        #expect(await TerminalProbe.eventually { await f.store.session(session.id)?.terminals.first?.state == .exited })

        _ = try await f.manager.restartTerminal(TerminalRestartParams(terminalID: info.id, cols: 80, rows: 24))
        let second = watch(try await f.terminals.attach(info.id))
        await second.waitFor("READY")
        // A scanner carried over would end `partial…READY…tail` here.
        await send(f.terminals, info.id, #"printf tail\aTAIL"#)
        await second.waitFor("TAIL")
        await send(f.terminals, info.id, #"printf \033]9;fresh\aFRESH"#)
        await second.waitFor("FRESH")
        #expect(await TerminalProbe.eventually { !alerts.all.isEmpty })
        #expect(alerts.all.map(\.body) == ["fresh"])
        await f.terminals.shutdown()
    }

    @Test func restoredScrollbackAndTheRestoredMarkerAreNeverScanned() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let firstAlerts = Alerts()
        firstAlerts.install(on: f.terminals)
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let probe = watch(try await f.terminals.attach(info.id))
        await probe.waitFor("READY")
        await send(f.terminals, info.id, #"printf \033]9;from the first run\aDONE"#)
        await probe.waitFor("DONE")
        #expect(await TerminalProbe.eventually { firstAlerts.all.count == 1 })
        // A clean stop persists the scrollback (OSC included) and leaves the terminal running on disk.
        await f.terminals.shutdown()

        let next = TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin", "HOME": f.temp.url.path] }, shell: f.shell.executable,
            registry: ProcessGroupRegistry(), paths: f.paths
        )
        let alerts = Alerts()
        alerts.install(on: next)
        await next.restoreAll()
        let restored = watch(try await next.attach(info.id))
        await restored.waitFor("from the first run")
        await restored.waitFor(TerminalSupervisor.restoredMarker)
        await restored.waitFor("READY")
        #expect(alerts.all.isEmpty)
        // The new shell's own output is scanned.
        await send(next, info.id, #"printf \033]9;second run\aSECOND"#)
        await restored.waitFor("SECOND")
        #expect(await TerminalProbe.eventually { !alerts.all.isEmpty })
        #expect(alerts.all.map(\.body) == ["second run"])
        await next.shutdown()
    }

    @Test func aClosedTerminalsRateLimitWindowIsForgotten() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let alerts = Alerts()
        alerts.install(on: f.terminals)
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let probe = watch(try await f.terminals.attach(info.id))
        await probe.waitFor("READY")
        await send(f.terminals, info.id, #"printf \033]9;one\aONE"#)
        await probe.waitFor("ONE")
        #expect(await TerminalProbe.eventually { alerts.all.count == 1 })
        try await f.terminals.close(info.id)
        // Closed: its window is gone with it.
        #expect(f.terminals.alerts.limiter.allow(info.id))
        await f.terminals.shutdown()
    }
}
