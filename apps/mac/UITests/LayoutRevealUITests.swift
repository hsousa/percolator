import PercolatorClient
import PercolatorProtocol
import XCTest

/// `layout.reveal` from an agent (#67): the agent's `.tool` connection (`ToolConnectionHelper`) reveals a tab of its own
/// session; the window showing that session selects it while the composer keeps keyboard focus.
final class LayoutRevealUITests: PercolatorUITestCase {
    private static let terminalTabPrefix = "tab-terminal:"

    private func hasKeyboardFocus(_ element: XCUIElement) -> Bool {
        (element.value(forKey: "hasKeyboardFocus") as? Bool) ?? false
    }

    private func wait(_ element: XCUIElement, _ format: String, _ value: Bool, timeout: TimeInterval = 10) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, NSNumber(value: value)), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Seeds a project, shows its home agent, prompts it once so the fake `claude` runs (its MCP grant lives as long as
    /// that process) and connects as that agent.
    private func start() async throws -> (home: Session, tool: ToolConnectionHelper) {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        let (client, _) = try await daemon.connect()
        try await client.prompt("hello", to: seed.root.agents[0].id)
        await client.close()
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        addTeardownBlock { await tool.close() }
        return (seed.root, tool)
    }

    private var terminalTabs: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", Self.terminalTabPrefix))
    }

    func testARevealedTabIsSelectedAndTheComposerKeepsFocus() async throws {
        let (home, tool) = try await start()
        // Two terminals in the bottom region: the second one opened is selected.
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(element("terminal-surface").waitForExistence(timeout: 30))
        app.typeKey("t", modifierFlags: .command)
        let twoTabs = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: terminalTabs)
        XCTAssertEqual(XCTWaiter().wait(for: [twoTabs], timeout: 30), .completed, "two terminal tabs never showed")

        let tabs = terminalTabs.allElementsBoundByIndex
        let hidden = try XCTUnwrap(tabs.first { !$0.isSelected }, "one terminal tab should be unselected")
        let shown = try XCTUnwrap(tabs.first { $0.isSelected }, "one terminal tab should be selected")
        let hiddenID = try XCTUnwrap(TerminalID(string: String(hidden.identifier.dropFirst(Self.terminalTabPrefix.count))))

        let composer = element("composer-field")
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.click()
        XCTAssertTrue(wait(composer, "hasKeyboardFocus == %@", true), "the composer never took focus")
        let title = app.windows.firstMatch.title

        let answer = try await tool.send(.layoutReveal(LayoutRevealParams(sessionID: home.id, surface: .terminal(hiddenID))))
        if case .failure(let error) = answer { XCTFail("layout.reveal refused: \(error.code) \(error.message)") }

        XCTAssertTrue(wait(hidden, "isSelected == %@", true), "the revealed terminal tab was not selected")
        XCTAssertTrue(wait(shown, "isSelected == %@", false), "the other terminal tab stayed selected")
        XCTAssertTrue(hasKeyboardFocus(composer), "the reveal moved keyboard focus off the composer")
        XCTAssertEqual(app.windows.firstMatch.title, title, "the reveal switched the window's session")
    }
}
