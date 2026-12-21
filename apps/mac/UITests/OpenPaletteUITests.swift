import PercolatorProtocol
import XCTest

/// The toolbar's + (#1428): the palette in its Open… scope lists the built-in tabs and the session's panels, ⇥
/// cycles the destination chip, a row opens there, and a panel declaring props asks for them first.
final class OpenPaletteUITests: PercolatorUITestCase {
    /// A host panel with one declared prop; it prints a loading tree (what it draws isn't asserted here).
    private func installPanel() throws {
        let folder = daemon.home.appending(path: "panels/issue", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"{"panelAPI":1,"capabilities":[],"title":"Issue","symbol":"number","run":["/bin/sh","-c","echo '{\"panelAPI\":1,\"body\":{\"kind\":\"loading\"}}'"],"props":{"issue":{"default":1,"ask":true}}}"#
            .write(to: folder.appending(path: "panel.json"), atomically: true, encoding: .utf8)
    }

    private func layout(of session: SessionID) async throws -> SessionLayout {
        let found = try await daemon.sessions().first { $0.id == session }
        return try XCTUnwrap(found?.effectiveLayout, "no session \(session)")
    }

    func testOpenListsTabsAndPanelsAndOpensWhereTheChipSays() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try installPanel()
        let session = seed.root.id
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))

        openAddPalette()
        XCTAssertTrue(element("palette-row-open:local:kind:files").waitForExistence(timeout: 5), "no Files row")
        XCTAssertTrue(element("palette-row-open:local:panel:issue").waitForExistence(timeout: 10), "the host's panel isn't listed")
        let chip = element("palette-destination")
        XCTAssertTrue((chip.label).contains("Auto"), "the chip starts on Auto: \(chip.label)")

        // Files, ⇥ to Tab: it opens in main, not its usual side.
        app.typeText("files")
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(element("palette-destination").label.contains("Tab"), "⇥ didn't move the chip to Tab")
        app.typeKey(.return, modifierFlags: [])
        _ = try await daemon.poll("Files opened in main", timeout: .seconds(10)) {
            try await self.layout(of: session).main.contains(.files) ? true : nil
        }

        // The panel asks for its prop, prefilled with the default, then opens with what was typed.
        openAddPalette()
        app.typeText("issue")
        XCTAssertTrue(element("palette-row-open:local:panel:issue").waitForExistence(timeout: 10))
        app.typeKey(.return, modifierFlags: [])
        let field = element("palette-form-field-issue")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the panel's props weren't asked for")
        XCTAssertEqual(field.value as? String, "1", "the field doesn't hold the default")
        app.typeKey("a", modifierFlags: .command)
        app.typeText("42")
        app.typeKey(.return, modifierFlags: [])
        let tabs = try await daemon.poll("the panel tab opened", timeout: .seconds(10)) {
            let found = try await self.daemon.sessions().first { $0.id == session }
            return found?.panelTabs?.first { $0.panel == "issue" }
        }
        XCTAssertEqual(tabs.props?["issue"], .number(42))
        XCTAssertTrue(element("tab-\(Surface.panel(tabs.id).id)").waitForExistence(timeout: 10), "the panel tab never showed")
    }
}
