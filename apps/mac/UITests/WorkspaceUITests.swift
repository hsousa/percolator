import PercolatorProtocol
import XCTest

final class WorkspaceUITests: PercolatorUITestCase {
    @MainActor private func launchAndSelectMain() async throws -> TestDaemon.Seed {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        return seed
    }

    @MainActor private func waitUntilGone(_ identifier: String, timeout: TimeInterval = 10) {
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: element(identifier)
        )
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: timeout), .completed)
    }

    @MainActor func testDiffTabOpensWithTheShortcutAndClosesWithItsButton() async throws {
        _ = try await launchAndSelectMain()
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        element("tab-close-diff").click()
        waitUntilGone("tab-diff")
    }

    /// Nothing opens an agent tab again yet, so closing it asks first; Cancel keeps it.
    @MainActor func testClosingTheAgentTabAsksFirst() async throws {
        let seed = try await launchAndSelectMain()
        let tab = "tab-agent:\(seed.sessions[0].agents[0].id)"
        XCTAssertTrue(element(tab).waitForExistence(timeout: 10))
        element("tab-close-agent:\(seed.sessions[0].agents[0].id)").click()
        XCTAssertTrue(element("tab-close-cancel").waitForExistence(timeout: 5))
        element("tab-close-cancel").click()
        waitUntilGone("tab-close-cancel")
        XCTAssertTrue(element(tab).exists)

        element("tab-close-agent:\(seed.sessions[0].agents[0].id)").click()
        XCTAssertTrue(element("tab-close-confirm").waitForExistence(timeout: 5))
        element("tab-close-confirm").click()
        waitUntilGone(tab)
    }

    @MainActor func testANewTerminalOpensABottomTabAndTheShortcutTogglesThePanel() async throws {
        _ = try await launchAndSelectMain()
        XCTAssertFalse(element("bottom-panel").exists) // no terminals: collapsed by default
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

    @MainActor func testALayoutChangeFromAnotherClientAppearsHere() async throws {
        let seed = try await launchAndSelectMain()
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        _ = try await client.applyLayout(.openTab(.diff, in: .main, at: nil), to: seed.sessions[0].id)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
    }

    @MainActor func testTheInspectorFollowsTheDaemonsCollapsedFlag() async throws {
        let seed = try await launchAndSelectMain()
        XCTAssertFalse(element("inspector-panel").exists)
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        _ = try await client.applyLayout(.setCollapsed(.side, false), to: seed.sessions[0].id)
        XCTAssertTrue(element("inspector-panel").waitForExistence(timeout: 10))
        _ = try await client.applyLayout(.setCollapsed(.side, true), to: seed.sessions[0].id)
        waitUntilGone("inspector-panel")
    }
}
