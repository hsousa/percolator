import PercolatorProtocol
import XCTest

/// ⌘T, ⌘W, ⇧⌘W and ⇧⌘T (#1535).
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
        // The main agent's tab: nothing closes.
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(element("workspace").exists, "⌘W closed the window")
        let main = try await layout(of: session).main
        XCTAssertEqual(main.count, 1)

        app.typeKey("t", modifierFlags: [.command, .shift])
        try await waitForLayout("Files is back", of: session) { $0.side == [.files] && !$0.sideCollapsed }
        app.typeKey("t", modifierFlags: [.command, .shift])
        try await waitForLayout("Diff is back before Files", of: session) { $0.side == [.diff, .files] }
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 5))
    }

    func testShiftCommandWClosesTheWindow() async throws {
        _ = try await start()
        app.typeKey("w", modifierFlags: [.command, .shift])
        waitUntilGone("workspace")
    }
}
