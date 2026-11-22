import PercolatorClient
import PercolatorProtocol
import XCTest

/// Proves the harness itself, with no app launched: a real daemon starts, seeds, survives a kill, and runs the scripted shell.
final class HarnessTests: XCTestCase {
    func testDaemonSeedsRestartsWithItsStateAndRunsTheScriptedShell() async throws {
        let daemon = try TestDaemon()
        defer { daemon.stop() }
        try await daemon.start()

        let seed = try await daemon.seed(sessions: ["main", "feature"])
        // The root session the harness made (named after the project) and the "feature" worktree.
        XCTAssertEqual(seed.sessions.count, 2)
        XCTAssertEqual(seed.root.workspace, .root)
        XCTAssertEqual(seed.sessions.map(\.name), ["demo", "feature"])

        daemon.kill()
        try await daemon.start()
        try await daemon.withConnection { client, welcome in
            XCTAssertEqual(welcome.snapshot.projects.map(\.id), [seed.project.id])
            XCTAssertEqual(Set(welcome.snapshot.sessions.map(\.name)), ["demo", "feature"])

            let session = try XCTUnwrap(welcome.snapshot.sessions.first { $0.id == seed.root.id })
            let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
            let (_, events) = try await client.subscribe(terminal: info.id)
            let sawReady = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    var output = Data()
                    for await event in events {
                        if case .output(let bytes) = event { output.append(bytes) }
                        if String(decoding: output, as: UTF8.self).contains("READY") { return true }
                    }
                    return false
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(30))
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            XCTAssertTrue(sawReady, "the scripted shell never printed READY")
        }
    }
}
