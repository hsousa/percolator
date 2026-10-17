import XCTest

final class AgentSurfaceUITests: PercolatorUITestCase {
    /// The recorded text turn (`Hello from Claude.`), replayed by a fake `claude` so no tokens are spent.
    private static let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/text-turn.jsonl")

    /// Writes the fake `claude` (reads one stdin line, prints the recorded turn, then idles until stdin closes) into the
    /// daemon's home and points the global config at it. `claude` is global-only: a repo's `.percolator.json` can't set it.
    private func installFakeClaude() throws {
        let turn = daemon.home.appending(path: "turn.jsonl")
        try FileManager.default.copyItem(at: Self.fixture, to: turn)
        let script = daemon.home.appending(path: "fake-claude")
        try "#!/bin/zsh -f\nIFS= read -r input || exit 0\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let config = #"{"claude":{"binaryPath":"\#(script.path)"}}"#
        try config.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    @MainActor func testSendingAPromptShowsTheAgentsReply() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        // The prompt echoes into the transcript and the recorded reply streams in.
        XCTAssertTrue(app.staticTexts["hello"].waitForExistence(timeout: 20))
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Hello from Claude'")).firstMatch.waitForExistence(timeout: 20)
        )
    }
}
