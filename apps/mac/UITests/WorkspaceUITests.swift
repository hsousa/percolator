import PercolatorProtocol
import XCTest

final class WorkspaceUITests: PercolatorUITestCase {
    private func launchAndSelectMain() async throws -> TestDaemon.Seed {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        return seed
    }

    func testDiffTabOpensWithTheShortcutAndClosesWithItsButton() async throws {
        _ = try await launchAndSelectMain()
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        clickCenter("tab-close-diff")
        waitUntilGone("tab-diff")
    }

    /// The session's main agent tab is permanent: it has no close button.
    func testTheMainAgentTabHasNoCloseButton() async throws {
        let seed = try await launchAndSelectMain()
        let agent = seed.sessions[0].agents[0].id
        XCTAssertTrue(element("tab-agent:\(agent)").waitForExistence(timeout: 10))
        XCTAssertFalse(element("tab-close-agent:\(agent)").exists)
    }

    func testANewTerminalOpensABottomTabAndTheShortcutTogglesThePanel() async throws {
        let seed = try await launchAndSelectMain()
        XCTAssertTrue(element("tab-agent:\(seed.sessions[0].agents[0].id)").waitForExistence(timeout: 10))
        XCTAssertFalse(element("bottom-panel").exists, "no terminals: collapsed by default")
        app.typeKey("t", modifierFlags: .command)
        let terminalTab = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'tab-terminal:'")).firstMatch
        XCTAssertTrue(terminalTab.waitForExistence(timeout: 20)) // the first terminal captures the shell environment (HOME is the temp home)
        XCTAssertTrue(element("bottom-panel").exists)
        app.typeKey("j", modifierFlags: .command)
        waitUntilGone("bottom-panel")
        app.typeKey("j", modifierFlags: .command)
        XCTAssertTrue(element("bottom-panel").waitForExistence(timeout: 5))
    }

    func testALayoutChangeFromAnotherClientAppearsHere() async throws {
        let seed = try await launchAndSelectMain()
        try await daemon.withConnection { client, _ in
            _ = try await client.applyLayout(.openTab(.diff, in: .main, at: nil), to: seed.sessions[0].id)
        }
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
    }

    func testTheInspectorFollowsTheDaemonsCollapsedFlag() async throws {
        let seed = try await launchAndSelectMain()
        // The workspace has rendered its layout (the agent tab is there) before "no inspector" means anything.
        XCTAssertTrue(element("tab-agent:\(seed.sessions[0].agents[0].id)").waitForExistence(timeout: 10))
        XCTAssertFalse(element("inspector-panel").exists, "collapsed by default")
        let session = seed.sessions[0].id
        try await daemon.withConnection { client, _ in _ = try await client.applyLayout(.setCollapsed(.side, false), to: session) }
        XCTAssertTrue(element("inspector-panel").waitForExistence(timeout: 10))
        try await daemon.withConnection { client, _ in _ = try await client.applyLayout(.setCollapsed(.side, true), to: session) }
        waitUntilGone("inspector-panel")
    }
}
