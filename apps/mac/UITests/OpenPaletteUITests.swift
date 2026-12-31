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

    /// The whole screen: the palette is its own panel over the window.
    private func attachScreen(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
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

    /// #1509: every region's tab bar ends in a + that opens Open… aimed at that region; the bottom's no longer opens a
    /// terminal by itself.
    func testARegionsPlusOpensOpenAimedAtThatRegion() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let session = seed.root.id
        try await daemon.withConnection { client, _ in
            _ = try await client.applyLayout(.setCollapsed(.side, false), to: session)
            _ = try await client.applyLayout(.setCollapsed(.bottom, false), to: session)
        }
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("side-region").waitForExistence(timeout: 10))
        XCTAssertTrue(element("bottom-region").waitForExistence(timeout: 10))
        XCTAssertTrue(element("region-add-main").waitForExistence(timeout: 10), "no + on the main tab bar")
        let bottomBefore = try await layout(of: session).bottom.count

        // The bottom's +: Open… on Bottom, no terminal of its own.
        let bottom = element("region-add-bottom")
        XCTAssertTrue(bottom.waitForExistence(timeout: 10), "no + on the bottom tab bar")
        bottom.click()
        let chip = element("palette-destination")
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the bottom's + didn't open Open…")
        XCTAssertTrue(chip.label.contains("Bottom"), "the chip isn't on Bottom: \(chip.label)")
        // The region it lands in is marked, and ⇥ moves the mark.
        XCTAssertTrue(element("palette-landing-bottom").waitForExistence(timeout: 5), "the bottom isn't marked")
        attachScreen("landing-subtle")
        app.typeKey(.tab, modifierFlags: [])
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(element("palette-landing-main").waitForExistence(timeout: 5), "⇥ didn't move the mark")
        attachScreen("landing-picked")
        // Esc closes the palette, not back to its root (else the side's + would toggle it closed).
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-field")
        waitUntilGone("palette-landing-main")
        let bottomAfter = try await layout(of: session).bottom.count
        XCTAssertEqual(bottomAfter, bottomBefore, "the bottom's + opened a tab by itself")

        // Both empty regions show the same view, its button aimed at its own region.
        XCTAssertTrue(element("region-empty-open-bottom").exists, "the empty bottom offers no tab")
        attachScreen("empty-regions")
        element("region-empty-open-side").click()
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the empty side's button didn't open Open…")
        XCTAssertTrue(chip.label.contains("Side"), "the chip isn't on Side: \(chip.label)")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-field")

        // The side's +: Open… on Side; Terminal (usually the bottom's) lands in the side.
        element("region-add-side").click()
        XCTAssertTrue(element("palette-destination").waitForExistence(timeout: 5), "the side's + didn't open Open…")
        XCTAssertTrue(element("palette-destination").label.contains("Side"), "the chip isn't on Side")
        XCTAssertTrue(element("palette-row-open:local:kind:terminal").waitForExistence(timeout: 5), "no Terminal row")
        app.typeText("terminal")
        app.typeKey(.return, modifierFlags: [])
        _ = try await daemon.poll("a terminal opened in the side", timeout: .seconds(10)) {
            try await self.layout(of: session).side.contains { if case .terminal = $0 { true } else { false } } ? true : nil
        }
    }
}
