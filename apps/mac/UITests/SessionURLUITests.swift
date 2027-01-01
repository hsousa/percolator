import PercolatorClient
import PercolatorProtocol
import XCTest

/// `percolator-dev://session?id=…` (what the menu bar helper's rows open) shows that session in the window; another
/// host's session or a malformed link changes nothing and never opens Add Host.
final class SessionURLUITests: PercolatorUITestCase {
    func testASessionLinkShowsThatSessionAndAForeignOneIsIgnored() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))

        // Another host's session and a malformed id: ignored. Links reach the app in order, so the next one deciding
        // the title shows these were handled without opening Add Host or another window.
        try await openLink(sessionURL("elsewhere:nope"))
        try await openLink(sessionURL("nocolon"))
        try await openLink(sessionURL(seed.sessions[1].id.description))
        waitForWindowTitle("other", timeout: 20)
        XCTAssertFalse(element("add-host-link").exists, "a session link never opens Add Host")

        try await openLink(sessionURL(seed.sessions[0].id.description))
        waitForRootTitle(timeout: 20)
        XCTAssertFalse(element("add-host-link").exists, "a session link never opens Add Host")
        let windows = app.windows.matching(NSPredicate(format: "identifier BEGINSWITH 'main'")).count
        XCTAssertLessThanOrEqual(windows, 1, "a link opened another main window")
    }

    /// An issue's link (#1709, the browsers' extension) opens New Session filled in, unsent.
    func testAnIssuesLinkOpensNewSession() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"], remotes: ["origin": "git@github.com:acme/demo.git"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        try await openLink(AppURLRoute.issueURL(
            XCTUnwrap(WorkItemRecognizer.item(for: "https://github.com/acme/demo/issues/42")), scheme: PairingLink.debugScheme))
        XCTAssertTrue(newSessionField().waitForExistence(timeout: 15), "New Session didn't open")
        XCTAssertEqual(element("palette-new-session-project").label, "demo")
        let sessions = try await daemon.sessions()
        XCTAssertFalse(sessions.contains { $0.workItem != nil }, "a link started a session")
    }

    private func sessionURL(_ id: String) throws -> URL {
        var components = URLComponents()
        components.scheme = "percolator-dev"
        components.host = "session"
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return try XCTUnwrap(components.url)
    }
}
