import PercolatorProtocol
import XCTest

final class BrowserTabTests: PercolatorUITestCase {
    /// New Browser Tab from the Add menu, an address typed into its focused field: the page loads, the tab shows the
    /// page's title, and the daemon keeps the committed URL and title (what a relaunch or a second client restores).
    func testABrowserTabLoadsALocalPageAndTheDaemonKeepsItsURLAndTitle() async throws {
        let server = try FixtureHTTPServer(html: "<!doctype html><html><head><title>Browser Fixture</title></head><body><p>Fixture body</p></body></html>")
        try await server.start()
        addTeardownBlock { server.stop() }
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))

        element("toolbar-add").click()
        XCTAssertTrue(element("add-browser").waitForExistence(timeout: 5), "the Add menu didn't open")
        element("add-browser").click()

        let field = element("browser-url-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(element("browser-empty").waitForExistence(timeout: 5), "a new tab shows its empty state")
        let focused = NSPredicate { object, _ in
            (object as? XCUIElement)?.value(forKey: "hasKeyboardFocus") as? Bool == true
        }
        let focusExpectation = XCTNSPredicateExpectation(predicate: focused, object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [focusExpectation], timeout: 5), .completed, "a new tab's address field has keyboard focus without a click")
        field.typeText(server.url + "\r")

        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-browser:")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        XCTAssertTrue(tab.staticTexts["Browser Fixture"].waitForExistence(timeout: 20), "the tab shows the page title")

        let stored = try await daemon.poll("the daemon keeps the tab's URL and title", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.name == "work" }?.browserTabs?.first { $0.title == "Browser Fixture" }
        }
        XCTAssertEqual(stored.url, server.url)
    }
}
