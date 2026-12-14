import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Holds a mirror without keeping it alive, to see it freed.
private final class WeakMirror: Sendable {
    weak let value: TerminalMirror?
    init(_ value: TerminalMirror?) { self.value = value }
}

/// The daemon mirrors every terminal (ADR 0049, #1385): it answers queries while no client is attached, follows the
/// session's reported theme, survives a restore, and is freed with its terminal.
@Suite(.timeLimit(.minutes(2))) struct TerminalMirrorSupervisorTests {
    static func hex(_ text: String) -> String { text.utf8.map { String(format: "%02x", $0) }.joined() }

    private static func openParams(_ session: Session) -> TerminalOpenParams {
        TerminalOpenParams(sessionID: session.id, preset: nil, cols: 100, rows: 30)
    }

    /// Runs the fake shell's `ask` with `query` (`printf` escapes) and returns what came back, as hex.
    private static func ask(_ f: ManagerFixture, _ id: TerminalID, _ query: String) async throws -> String {
        let file = f.shell.replyFile
        try? FileManager.default.removeItem(at: file)
        #expect(await f.terminals.write(Data("ask \(query)\n".utf8), to: id))
        #expect(await TerminalProbe.eventually { FileManager.default.fileExists(atPath: file.path) })
        return (try? String(contentsOf: file, encoding: .utf8)) ?? "<none>"
    }

    @Test func answersOnlyWhileNoClientIsAttached() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(Self.openParams(session))

        #expect(try await Self.ask(f, info.id, #"\033[c"#) == Self.hex("\u{1B}[?62;22c"))
        #expect(try await Self.ask(f, info.id, #"\033[>q"#) == Self.hex("\u{1B}P>|Percolator \(PercolatorCoreVersion.current)\u{1B}\\"))

        let attachment = try await f.terminals.attach(info.id)
        #expect(try await Self.ask(f, info.id, #"\033[c"#) == "", "an attached older client answers, never both")
        attachment.detach()
        #expect(try await Self.ask(f, info.id, #"\033[5n"#) == Self.hex("\u{1B}[0n"))
        await f.terminals.shutdown()
    }

    /// With only 198+ clients attached the daemon answers every query, exactly once (#1386).
    @Test func answersWhileOnlyNewClientsAreAttached() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(Self.openParams(session))
        let first = try await f.terminals.attach(info.id, answersQueries: false)
        let second = try await f.terminals.attach(info.id, answersQueries: false)
        #expect(first.snapshot && second.snapshot)
        #expect(try await Self.ask(f, info.id, #"\033[c"#) == Self.hex("\u{1B}[?62;22c"))
        #expect(try await Self.ask(f, info.id, #"\033[5n"#) == Self.hex("\u{1B}[0n"), "once: no client answers too")

        // An older client joining silences the daemon until it leaves.
        let old = try await f.terminals.attach(info.id)
        #expect(!old.snapshot)
        #expect(try await Self.ask(f, info.id, #"\033[c"#) == "")
        old.detach()
        #expect(try await Self.ask(f, info.id, #"\033[c"#) == Self.hex("\u{1B}[?62;22c"))
        first.detach()
        second.detach()
        await f.terminals.shutdown()
    }

    /// A new client attaching to a restored terminal is painted from the persisted scrollback.
    @Test func aRestoredTerminalAttachesFromItsSnapshot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        #expect(await f.terminals.write(Data("exit 0\n".utf8), to: info.id))
        #expect(await TerminalProbe.eventually { await f.store.session(session.id)?.terminals.first?.state == .exited })
        await f.terminals.shutdown()

        let persisted = Data("restored text\r\n".utf8)
        let store = ScrollbackStore(directory: f.paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
        try store.write(info.id, endOffset: 1_000 + UInt64(persisted.count), data: persisted)
        let next = TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin"] }, shell: f.shell.executable, registry: ProcessGroupRegistry(), paths: f.paths
        )
        await next.restoreAll()
        let attachment = try await next.attach(info.id, answersQueries: false)
        #expect(attachment.snapshot)
        #expect(attachment.replayStart == 0)
        #expect(attachment.replayEnd == UInt64(attachment.replay.count))
        #expect(attachment.liveStart == 1_000 + UInt64(persisted.count))
        #expect(attachment.streamOffset(attachment.liveStart) == attachment.replayEnd)
        #expect(String(decoding: attachment.replay, as: UTF8.self).contains("restored text"))
        attachment.detach()
        await next.shutdown()
    }

    /// A restored terminal whose scrollback file is gone still gets a mirror, and a new client its snapshot.
    @Test func aRestoredTerminalWithoutScrollbackStillAttachesFromASnapshot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        #expect(await f.terminals.write(Data("exit 0\n".utf8), to: info.id))
        #expect(await TerminalProbe.eventually { await f.store.session(session.id)?.terminals.first?.state == .exited })
        await f.terminals.shutdown()
        let store = ScrollbackStore(directory: f.paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
        store.remove(info.id)

        let next = TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin"] }, shell: f.shell.executable, registry: ProcessGroupRegistry(), paths: f.paths
        )
        await next.restoreAll()
        #expect(await next.mirrorForTesting(info.id) != nil)
        let attachment = try await next.attach(info.id, answersQueries: false)
        #expect(attachment.snapshot)
        #expect(attachment.liveStart == 0)
        attachment.detach()
        await next.shutdown()
    }

    @Test func reportsTheSessionsLastTheme() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(Self.openParams(session))
        #expect(try await Self.ask(f, info.id, #"\033[?996n"#) == Self.hex("\u{1B}[?997;1n"))

        await f.terminals.setTheme(TerminalThemeParams(sessionID: session.id, scheme: .light, foreground: "#000000", background: "#FFFFFF"))
        #expect(try await Self.ask(f, info.id, #"\033[?996n"#) == Self.hex("\u{1B}[?997;2n"))
        #expect(try await Self.ask(f, info.id, #"\033]11;?\a"#) == Self.hex("\u{1B}]11;rgb:ffff/ffff/ffff\u{07}"))

        // A terminal opened later starts with the session's theme.
        let later = try await f.manager.openTerminal(Self.openParams(session))
        #expect(try await Self.ask(f, later.id, #"\033[?996n"#) == Self.hex("\u{1B}[?997;2n"))
        await f.terminals.shutdown()
    }

    /// A restarted shell answers again, and modes the dead program left on (2031 colour scheme reports) don't reach it.
    @Test func restartAnswersTheNewShellWithoutTheOldModes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(Self.openParams(session))
        #expect(try await Self.ask(f, info.id, #"\033[?2031h\033[5n"#) == Self.hex("\u{1B}[0n"))
        #expect(await f.terminals.write(Data("exit 0\n".utf8), to: info.id))
        #expect(await TerminalProbe.eventually { await f.store.session(session.id)?.terminals.first?.state == .exited })

        _ = try await f.manager.restartTerminal(TerminalRestartParams(terminalID: info.id, cols: 100, rows: 30))
        await f.terminals.setTheme(TerminalThemeParams(sessionID: session.id, scheme: .light))
        #expect(try await Self.ask(f, info.id, #"\033[5n"#) == Self.hex("\u{1B}[0n"), "no 997 push into the new shell")
        await f.terminals.shutdown()
    }

    @Test func resizeKeepsTheMirrorAndCloseFreesIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(Self.openParams(session))
        let mirror = WeakMirror(await f.terminals.mirrorForTesting(info.id))
        #expect(mirror.value != nil)

        try await f.terminals.resize(info.id, cols: 50, rows: 12)
        #expect(await f.terminals.mirrorForTesting(info.id) === mirror.value)
        #expect(try await Self.ask(f, info.id, #"\033[99;99H\033[6n"#) == Self.hex("\u{1B}[12;50R"))

        try await f.manager.closeTerminal(info.id)
        #expect(await f.terminals.mirrorForTesting(info.id) == nil)
        #expect(await TerminalProbe.eventually { mirror.value == nil }, "the closed terminal's mirror leaked")
        await f.terminals.shutdown()
    }

    @Test func archiveFreesTheMirrorsAndTheTheme() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(Self.openParams(session))
        await f.terminals.setTheme(TerminalThemeParams(sessionID: session.id, scheme: .light))
        let mirror = WeakMirror(await f.terminals.mirrorForTesting(info.id))
        #expect(mirror.value != nil)

        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: true))
        #expect(await f.terminals.mirrorForTesting(info.id) == nil)
        #expect(await TerminalProbe.eventually { mirror.value == nil }, "the archived terminal's mirror leaked")
        #expect(await f.terminals.themeForTesting(session.id) == nil)
        await f.terminals.shutdown()
    }

    /// The memory the mirrors hold counts toward their sessions.
    @Test func memoryIsReportedPerSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(Self.openParams(session))
        #expect(try await Self.ask(f, info.id, #"\033[5n"#) == Self.hex("\u{1B}[0n"))
        let bytes = await f.terminals.mirrorMemory(of: [session.id])
        #expect(bytes > 0)
        #expect(await f.terminals.mirrorMemory(of: []) == 0)

        // Both disk usage views carry it on the session's checkout.
        let project = try await f.manager.diskUsage(DiskUsageParams(projectID: session.projectID, refresh: true))
        #expect(project.checkouts.first { $0.sessionIDs.contains(session.id) }?.terminalMemoryBytes ?? 0 > 0)
        let own = try await f.manager.diskUsage(DiskUsageParams(projectID: session.projectID, sessionID: session.id))
        #expect(own.checkouts.first?.terminalMemoryBytes ?? 0 > 0)
        await f.terminals.shutdown()
    }

    /// A restored terminal's mirror is rebuilt from its persisted scrollback, and queries in it go unanswered.
    @Test func restoreRebuildsTheScreenFromTheScrollback() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        #expect(await f.terminals.write(Data("exit 0\n".utf8), to: info.id))
        #expect(await TerminalProbe.eventually { await f.store.session(session.id)?.terminals.first?.state == .exited })
        await f.terminals.shutdown()

        let persisted = TerminalMirrorFixtures.bytes + Data("\u{1B}[c".utf8)
        let store = ScrollbackStore(directory: f.paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
        try store.write(info.id, endOffset: UInt64(persisted.count), data: persisted)

        let next = TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin"] }, shell: f.shell.executable, registry: ProcessGroupRegistry(), paths: f.paths
        )
        await next.restoreAll()
        let mirror = try #require(await next.mirrorForTesting(info.id))
        let reference = try TerminalMirror(columns: 80, rows: 24, theme: .default)
        reference.feed(persisted, answering: false)
        #expect(await mirror.screen() == reference.screen())
        #expect(await mirror.screen().contains("hello vim"))
        await next.shutdown()
    }

    /// Idle scrollback is compressed on the supervisor's clock once a terminal has been quiet for a tick.
    @Test func quietMirrorsAreCompressedOnTheTick() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(flushClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(Self.openParams(session))
        #expect(await f.terminals.write(Data("spew 20000\n".utf8), to: info.id))
        #expect(try await Self.ask(f, info.id, #"\033[5n"#) == Self.hex("\u{1B}[0n"))
        let mirror = try #require(await f.terminals.mirrorForTesting(info.id))
        await mirror.drained()
        let before = await mirror.residentBytes()

        // First tick: the output since the last look is noted. Second: quiet for a whole tick, compressed.
        for _ in 0 ..< 2 {
            await clock.waitForSleepers()
            clock.advance(by: TerminalSupervisor.flushInterval)
        }
        await clock.waitForSleepers()
        #expect(await mirror.residentBytes() < before)
        await f.terminals.shutdown()
    }
}
