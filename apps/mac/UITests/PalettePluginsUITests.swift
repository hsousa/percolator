import PercolatorProtocol
import XCTest

/// The palette's built-in plugins (#865) against a real daemon: a session row opens here (↵) or in a new window (⌘↵),
/// Archive asks in a pushed step, a Settings row opens its pane.
final class PalettePluginsUITests: PercolatorUITestCase {
    private func launch() async throws -> TestDaemon.Seed {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature", "docs"])
        launchApp()
        XCTAssertTrue(element("session-row-docs").waitForExistence(timeout: 20))
        return seed
    }

    /// `fromMenu`: Session > Command Palette… (with a composer focused, ⌘K is the composer's own link shortcut).
    private func openPalette(typing query: String, fromMenu: Bool = false) {
        if fromMenu {
            app.menuBars.menuBarItems["Session"].click()
            app.menuItems["Command Palette…"].click()
        } else {
            app.typeKey("k", modifierFlags: .command)
        }
        XCTAssertTrue(element("palette-field").waitForExistence(timeout: 5), "no palette")
        app.typeText(query)
    }

    private func session(_ name: String, in seed: TestDaemon.Seed) throws -> Session {
        try XCTUnwrap(seed.sessions.first { $0.name == name })
    }

    /// A This Mac session's palette row id.
    private func row(_ name: String, in seed: TestDaemon.Seed) throws -> String {
        "palette-row-session:local:\(try session(name, in: seed).id)"
    }

    func testASessionRowOpensHereAndInANewWindow() async throws {
        let seed = try await launch()
        openPalette(typing: "feature")
        XCTAssertTrue(element(try row("feature", in: seed)).waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-field")
        waitForWindowTitle("feature")

        openPalette(typing: "docs", fromMenu: true)
        XCTAssertTrue(element(try row("docs", in: seed)).waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: .command)
        let two = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: app.windows)
        XCTAssertEqual(XCTWaiter().wait(for: [two], timeout: 10), .completed, "⌘↵ opened no window")
        let docs = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title BEGINSWITH %@", "docs – "), object: app.windows.firstMatch)
        XCTAssertEqual(XCTWaiter().wait(for: [docs], timeout: 10), .completed, "the new window doesn't show docs")
    }

    func testArchiveAsksInAPushedStep() async throws {
        let seed = try await launch()
        let docs = try session("docs", in: seed)
        openPalette(typing: "docs")
        XCTAssertTrue(element(try row("docs", in: seed)).waitForExistence(timeout: 5))
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(element("palette-action-archive").waitForExistence(timeout: 5), "no Archive action")
        app.typeText("archive")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("palette-row-archive-confirm:local:\(docs.id)").waitForExistence(timeout: 5), "no confirm step")
        XCTAssertTrue(element("session-row-docs").exists, "nothing is archived before the confirm")
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("session-row-docs", timeout: 15)
    }

    func testASettingsRowOpensItsPane() async throws {
        _ = try await launch()
        openPalette(typing: "build queue settings")
        XCTAssertTrue(element("palette-row-settings-pane:build-queue").waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        let pane = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN %@", ["build-queue-pane", "build-queue-loading"])).firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 10), "Settings didn't open on Build queue")
    }
}
