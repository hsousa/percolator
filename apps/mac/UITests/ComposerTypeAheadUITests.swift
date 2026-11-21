import AppKit
import XCTest

/// Typing with nothing focused goes to the shown agent's composer (#600, #889), however focus was lost: a session picked in
/// the sidebar, a tab clicked in the strip, the window coming back from another app.
final class ComposerTypeAheadUITests: PercolatorUITestCase {
    private var field: XCUIElement { element("composer-field") }

    private func assertTypingReachesTheComposer(_ after: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no composer", file: file, line: line)
        app.typeText("hi")
        let typed = field.value as? String ?? ""
        XCTAssertEqual(typed, "hi", "typing after \(after) did not reach the composer", file: file, line: line)
    }

    func testTypingAfterPickingASessionInTheSidebarGoesToTheComposer() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        selectHomeAgent(timeout: 20)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let work = element("session-row-work")
        XCTAssertTrue(work.waitForExistence(timeout: 10), "no row for work")
        work.click()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        assertTypingReachesTheComposer("picking a session in the sidebar")
    }

    func testTypingAfterClickingTheAgentTabGoesToTheComposer() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome(timeout: 20)
        waitForHomeTitle()
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-agent:'")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the home has no agent tab")
        tab.click()
        waitUntilGone("home-surface")
        assertTypingReachesTheComposer("clicking the agent tab")
    }

    /// A terminal held focus; a click on the agent's reply moves the person back to the agent.
    func testTypingAfterClickingTheReplyWhileATerminalHadFocusGoesToTheComposer() async throws {
        let (_, _, reply) = try await sendHelloAndWait()
        app.typeKey("t", modifierFlags: .command)
        let terminalTab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-terminal:'")).firstMatch
        XCTAssertTrue(terminalTab.waitForExistence(timeout: 20))
        let panel = element("bottom-panel")
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).click()
        reply.click()
        assertTypingReachesTheComposer("clicking the reply while a terminal had focus")
    }

    /// A browser page held focus; a click on the agent's reply moves the person back to the agent.
    func testTypingAfterClickingTheReplyWhileABrowserHadFocusGoesToTheComposer() async throws {
        try requireEmbeddedBrowserHost()
        let server = try FixtureHTTPServer(html: "<!doctype html><html><head><title>Focus Fixture</title></head><body><p>Fixture body</p></body></html>")
        try await server.start()
        addTeardownBlock { server.stop() }
        let (_, _, reply) = try await sendHelloAndWait()
        element("toolbar-add").click()
        XCTAssertTrue(element("add-browser").waitForExistence(timeout: 5), "the Add menu didn't open")
        element("add-browser").click()
        let url = element("browser-url-field")
        XCTAssertTrue(url.waitForExistence(timeout: 10))
        url.typeText(server.url + "\r")
        let browserTab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-browser:'")).firstMatch
        XCTAssertTrue(browserTab.waitForExistence(timeout: 10))
        XCTAssertTrue(browserTab.staticTexts["Focus Fixture"].waitForExistence(timeout: 20), "the page didn't load")
        let panel = element("inspector-panel")
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).click()
        reply.click()
        assertTypingReachesTheComposer("clicking the reply while a browser page had focus")
    }

    func testTypingAfterTheWindowComesBackGoesToTheComposer() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHomeAgent(timeout: 20)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        XCTAssertTrue(finder.wait(for: .runningForeground, timeout: 10))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        assertTypingReachesTheComposer("the window came back from another app")
    }
}
