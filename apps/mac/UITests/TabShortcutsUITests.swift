import PercolatorProtocol
import XCTest

/// ⌘T, ⌘W, ⇧⌘W and ⇧⌘T (#1535), on an agent too (#1454).
final class TabShortcutsUITests: PercolatorUITestCase {
    private func layout(of session: SessionID) async throws -> SessionLayout {
        let found = try await daemon.sessions().first { $0.id == session }
        return try XCTUnwrap(found?.effectiveLayout, "no session \(session)")
    }

    private func waitForLayout(_ what: String, of session: SessionID, _ holds: @escaping @Sendable (SessionLayout) -> Bool) async throws {
        _ = try await daemon.poll(what, timeout: .seconds(10)) { holds(try await self.layout(of: session)) ? true : nil }
    }

    /// Diff then Files in the side, the window on the session.
    private func start() async throws -> SessionID {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let session = seed.root.id
        try await daemon.withConnection { client, _ in
            _ = try await client.applyLayout(.openTab(.diff, in: .side, at: nil), to: session)
            _ = try await client.applyLayout(.openTab(.files, in: .side, at: nil), to: session)
            _ = try await client.applyLayout(.setCollapsed(.side, false), to: session)
        }
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        return session
    }

    func testCommandTOpensOpenAimedAtTheFocusedRegion() async throws {
        let session = try await start()
        element("tab-files").click()
        app.typeKey("t", modifierFlags: .command)
        let chip = element("palette-destination")
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "⌘T didn't open Open…")
        XCTAssertTrue(chip.label.contains("Side"), "the chip isn't on Side: \(chip.label)")
        app.typeText("terminal")
        app.typeKey(.return, modifierFlags: [])
        try await waitForLayout("a terminal opened in the side", of: session) {
            $0.side.contains { if case .terminal = $0 { true } else { false } }
        }
    }

    func testCommandWClosesTabsNeverTheWindowAndShiftCommandTBringsThemBack() async throws {
        let session = try await start()
        element("tab-diff").click()
        app.typeKey("w", modifierFlags: .command)
        waitUntilGone("tab-diff")
        app.typeKey("w", modifierFlags: .command)
        try await waitForLayout("the emptied side collapsed", of: session) { $0.side.isEmpty && $0.sideCollapsed }
        // The session's only agent closes too, and with nothing left ⌘W still leaves the window.
        let main = try await layout(of: session).main
        XCTAssertEqual(main.count, 1)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(element("main-region-new-agent").waitForExistence(timeout: 10), "the empty main region offers no agent")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(element("workspace").exists, "⌘W closed the window")

        app.typeKey("t", modifierFlags: [.command, .shift])
        try await waitForLayout("the same agent is back", of: session) { $0.main == main }
        app.typeKey("t", modifierFlags: [.command, .shift])
        try await waitForLayout("Files is back", of: session) { $0.side == [.files] && !$0.sideCollapsed }
        app.typeKey("t", modifierFlags: [.command, .shift])
        try await waitForLayout("Diff is back before Files", of: session) { $0.side == [.diff, .files] }
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 5))
    }

    /// ⌘T → New Agent → a prompt: a second tab with its own conversation, named from the prompt; ⌘W closes it, ⇧⌘T brings
    /// the same one back.
    func testNewAgentOpensItsOwnTabWhichClosesAndComesBack() async throws {
        try installRecordedFakeClaude()
        let session = try await start()
        let first = try await layout(of: session).main
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(element("palette-destination").waitForExistence(timeout: 5), "⌘T didn't open Open…")
        app.typeText("new agent")
        app.typeKey(.return, modifierFlags: [])
        let field = element("palette-new-agent").descendants(matching: .any).matching(identifier: "composer-field").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "New Agent didn't open in the palette")
        field.click()
        field.typeText("check the tests")
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-new-agent", timeout: 20)

        try await waitForLayout("the agent's tab", of: session) { $0.main.count == 2 }
        let both = try await layout(of: session).main
        XCTAssertEqual(both.first, first.first)
        let tab = element("tab-\(both[1].id)")
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        let transcript = app.scrollViews["transcript"].firstMatch
        let reply = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20), "the new agent isn't shown, or its prompt never ran")
        _ = try await daemon.poll("the agent is idle", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == session }?.agents.allSatisfy { $0.turn == nil } == true ? true : nil
        }

        app.typeKey("w", modifierFlags: .command)
        try await waitForLayout("the agent closed", of: session) { $0.main == first }
        app.typeKey("t", modifierFlags: [.command, .shift])
        try await waitForLayout("the same agent is back", of: session) { $0.main == both }
        XCTAssertTrue(reply.waitForExistence(timeout: 20), "it came back without its conversation")
    }

    func testShiftCommandWClosesTheWindow() async throws {
        _ = try await start()
        app.typeKey("w", modifierFlags: [.command, .shift])
        waitUntilGone("workspace")
    }
}
