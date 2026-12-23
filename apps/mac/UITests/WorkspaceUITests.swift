import PercolatorProtocol
import XCTest

final class WorkspaceUITests: PercolatorUITestCase {
    private func launchAndSelectHome() async throws -> TestDaemon.Seed {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        return seed
    }

    /// Tab bars head every region card, solid, above their surface (#1501): a tab still takes the click after the
    /// composer or the transcript took one (#1485: a tab bar in a `.safeAreaBar` lost it), in main, side and bottom.
    func testTabsTakeClicksAfterTheComposerAndTranscriptInEveryRegion() async throws {
        try installFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let session = seed.sessions[0].id
        let agentTab = "tab-agent:\(seed.sessions[0].agents[0].id)"
        try await daemon.withConnection { client, _ in
            _ = try await client.applyLayout(
                [.openTab(.diff, in: .main, at: nil), .openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)],
                to: session
            )
        }
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("side-region").waitForExistence(timeout: 10))
        sendPrompt("hello") // a transcript to click
        let transcript = app.scrollViews["transcript"].firstMatch
        let reply = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20))
        app.typeKey("t", modifierFlags: .command)
        let terminalTab = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'tab-terminal:'")).firstMatch
        XCTAssertTrue(terminalTab.waitForExistence(timeout: 20)) // the first terminal captures the shell environment

        element(agentTab).click()
        assertSelected(agentTab)
        let composer = element("composer-field")
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.click()
        element("tab-diff").click()
        assertSelected("tab-diff")

        element(agentTab).click()
        assertSelected(agentTab)
        XCTAssertTrue(transcript.waitForExistence(timeout: 10))
        transcript.click()
        element("tab-files").click()
        assertSelected("tab-files")
        composer.click()
        terminalTab.click()
        assertSelected(terminalTab, "the bottom tab bar's terminal")
    }

    /// #1502: the focused region follows clicks and ⌃⌘ + arrow, and typing goes there; a hidden region is no target.
    func testRegionFocusFollowsClicksAndTheArrowCommands() async throws {
        try installFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let agentTab = "tab-agent:\(seed.sessions[0].agents[0].id)"
        try await daemon.withConnection { client, _ in
            _ = try await client.applyLayout([.openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)], to: seed.sessions[0].id)
        }
        launchApp()
        selectRootAgent(timeout: 20)
        let composer = element("composer-field")
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.click()
        assertFocused(element(agentTab))

        app.typeKey(.downArrow, modifierFlags: [.command, .control]) // the bottom region is hidden
        assertFocused(element(agentTab))
        app.typeKey(.rightArrow, modifierFlags: [.command, .control])
        assertFocused(element("tab-files"))
        XCTAssertNotEqual(element(agentTab).value as? String, "Focused")
        app.typeKey(.leftArrow, modifierFlags: [.command, .control])
        assertFocused(element(agentTab))
        app.typeText("typed after the arrow")
        XCTAssertTrue((composer.value as? String ?? "").contains("typed after the arrow"), "the composer has the keyboard")

        app.typeKey("t", modifierFlags: .command)
        let terminalTab = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'tab-terminal:'")).firstMatch
        XCTAssertTrue(terminalTab.waitForExistence(timeout: 20)) // the first terminal captures the shell environment
        assertFocused(terminalTab)
        app.typeKey(.upArrow, modifierFlags: [.command, .control])
        assertFocused(element(agentTab))
        app.typeKey(.downArrow, modifierFlags: [.command, .control])
        assertFocused(terminalTab)
        composer.click()
        assertFocused(element(agentTab))
        element("tab-files").click()
        assertFocused(element("tab-files"))
    }

    private func assertFocused(_ tab: XCUIElement, line: UInt = #line) {
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Focused'"), object: tab)
        XCTAssertEqual(XCTWaiter().wait(for: [focused], timeout: 5), .completed, "\(tab) is not in the focused region", line: line)
    }

    private func assertSelected(_ id: String) {
        let tab = element(id)
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "no \(id)")
        assertSelected(tab, id)
    }

    private func assertSelected(_ tab: XCUIElement, _ name: String) {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: tab)
        XCTAssertEqual(XCTWaiter().wait(for: [selected], timeout: 5), .completed, "\(name) not selected")
    }

    func testDiffTabOpensWithTheShortcutAndClosesWithItsButton() async throws {
        _ = try await launchAndSelectHome()
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        element("tab-close-diff").click()
        waitUntilGone("tab-diff")
    }

    /// Another tab's icon selects it, a double-click included; with ⌘ held it is the close button.
    func testAnotherTabsIconSelectsItAndClosesItWithCommand() async throws {
        let seed = try await launchAndSelectHome()
        let agentTab = "tab-agent:\(seed.sessions[0].agents[0].id)"
        app.typeKey("d", modifierFlags: .command)
        assertSelected("tab-diff")
        element(agentTab).click()
        assertSelected(agentTab)
        let icon = element("tab-diff").coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 15, dy: 0))
        icon.doubleClick()
        assertSelected("tab-diff")
        element(agentTab).click()
        assertSelected(agentTab)
        XCUIElement.perform(withKeyModifiers: .command) {
            icon.hover()
            XCTAssertTrue(element("tab-close-diff").waitForExistence(timeout: 5), "⌘ shows no close button")
            icon.click()
        }
        waitUntilGone("tab-diff")
    }

    /// The session's main agent tab is permanent: it has no close button.
    func testTheMainAgentTabHasNoCloseButton() async throws {
        let seed = try await launchAndSelectHome()
        let agent = seed.sessions[0].agents[0].id
        XCTAssertTrue(element("tab-agent:\(agent)").waitForExistence(timeout: 10))
        XCTAssertFalse(element("tab-close-agent:\(agent)").exists)
    }

    func testANewTerminalOpensABottomTabAndTheShortcutTogglesThePanel() async throws {
        let seed = try await launchAndSelectHome()
        XCTAssertTrue(element("tab-agent:\(seed.sessions[0].agents[0].id)").waitForExistence(timeout: 10))
        XCTAssertFalse(element("bottom-region").exists, "no terminals: collapsed by default")
        app.typeKey("t", modifierFlags: .command)
        let terminalTab = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'tab-terminal:'")).firstMatch
        XCTAssertTrue(terminalTab.waitForExistence(timeout: 20)) // the first terminal captures the shell environment (HOME is the temp home)
        XCTAssertTrue(element("bottom-region").exists)
        app.typeKey("j", modifierFlags: .command)
        waitUntilGone("bottom-region")
        app.typeKey("j", modifierFlags: .command)
        XCTAssertTrue(element("bottom-region").waitForExistence(timeout: 5))
    }

    func testALayoutChangeFromAnotherClientAppearsHere() async throws {
        let seed = try await launchAndSelectHome()
        try await daemon.withConnection { client, _ in
            _ = try await client.applyLayout(.openTab(.diff, in: .main, at: nil), to: seed.sessions[0].id)
        }
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
    }

    func testTheInspectorFollowsTheDaemonsCollapsedFlag() async throws {
        let seed = try await launchAndSelectHome()
        // The workspace has rendered its layout (the agent tab is there) before "no inspector" means anything.
        XCTAssertTrue(element("tab-agent:\(seed.sessions[0].agents[0].id)").waitForExistence(timeout: 10))
        XCTAssertFalse(element("side-region").exists, "collapsed by default")
        let session = seed.sessions[0].id
        try await daemon.withConnection { client, _ in _ = try await client.applyLayout(.setCollapsed(.side, false), to: session) }
        XCTAssertTrue(element("side-region").waitForExistence(timeout: 10))
        try await daemon.withConnection { client, _ in _ = try await client.applyLayout(.setCollapsed(.side, true), to: session) }
        waitUntilGone("side-region")
    }
}
