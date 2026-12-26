import PercolatorClient
import PercolatorProtocol
import XCTest

/// Start Session in the browser (#1617): an issue's page offers it, New Session opens on the issue with its prompt filled
/// in, and once the session exists the same page shows it. No network: the page never loads, the tab's address is what counts.
final class IssueSessionUITests: PercolatorUITestCase {
    override var requiresBrowserHost: Bool { true }

    override func makeDaemon() throws -> TestDaemon { try TestDaemon(browserOffline: true) }

    private static let issue = "https://github.com/acme/demo/issues/42"

    private func waitForTitle(_ title: String, of button: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let shows = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@ OR title == %@", title, title), object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [shows], timeout: 15), .completed, "the button reads \"\(button.label)\"", file: file, line: line)
    }

    func testAnIssuesPageStartsItsSessionThenShowsIt() async throws {
        try installRecordedFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"], remotes: ["origin": "git@github.com:acme/demo.git"])
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        addTab("browser")
        XCTAssertTrue(element("browser-url-field").waitForExistence(timeout: 10))
        let button = element("browser-work-item")
        XCTAssertFalse(button.exists, "a blank tab offers nothing")
        let sessions = try await daemon.sessions()
        let work = try XCTUnwrap(sessions.first { $0.name == "work" })
        let page = element("tab-\(Surface.browser(try await daemon.openBrowser(Self.issue, in: work.id)).id)")
        XCTAssertTrue(page.waitForExistence(timeout: 10), "the issue's tab didn't open")
        page.click()
        XCTAssertTrue(button.waitForExistence(timeout: 20), "the issue's page has no button")
        waitForTitle("Start Session", of: button)

        // `gh` is missing here: New Session opens without a title, in the project of the issue's repository.
        button.click()
        XCTAssertTrue(newSessionField().waitForExistence(timeout: 10), "New Session didn't open")
        XCTAssertEqual(element("palette-new-session-project").label, "demo")
        XCTAssertTrue(element("palette-new-session-item").exists, "the issue isn't shown above the message")
        let filled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "Work on #42\n\(Self.issue)"), object: newSessionField())
        XCTAssertEqual(XCTWaiter().wait(for: [filled], timeout: 5), .completed, "the message holds \"\(newSessionField().value ?? "")\"")
        newSessionField().click()
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-new-session", timeout: 20)

        let made = try await daemon.poll("a session on the issue", timeout: .seconds(20)) {
            try await self.daemon.sessions().first { $0.workItem?.url == Self.issue }
        }
        XCTAssertEqual(made.workItem?.reference, "#42")

        element("session-row-work").click()
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        waitForTitle("Show Session", of: button)
        button.click()
        waitUntilGone("browser-work-item")
    }
}
