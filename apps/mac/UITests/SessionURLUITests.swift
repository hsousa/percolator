import AppKit
import PercolatorProtocol
import XCTest

/// `percolator-dev://session?id=…` (what the menu bar helper's rows open) shows that session in the window; another
/// host's session or a malformed link changes nothing and never opens Add Host.
final class SessionURLUITests: PercolatorUITestCase {
    func testASessionLinkShowsThatSessionAndAForeignOneIsIgnored() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))

        // Another host's session and a malformed id: ignored. Links reach the app in order, so the next one deciding
        // the title shows these were handled without opening Add Host or another window.
        try await openLink(sessionURL("elsewhere:nope"))
        try await openLink(sessionURL("nocolon"))
        try await openLink(sessionURL(seed.sessions[1].id.description))
        waitForWindowTitle("other", timeout: 20)
        XCTAssertFalse(element("add-host-link").exists, "a session link never opens Add Host")

        try await openLink(sessionURL(seed.sessions[0].id.description))
        waitForWindowTitle("main", timeout: 20)
        XCTAssertFalse(element("add-host-link").exists, "a session link never opens Add Host")
        let windows = app.windows.matching(NSPredicate(format: "identifier BEGINSWITH 'main'")).count
        XCTAssertLessThanOrEqual(windows, 1, "a link opened another main window")
    }

    private func sessionURL(_ id: String) throws -> URL {
        var components = URLComponents()
        components.scheme = "percolator-dev"
        components.host = "session"
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return try XCTUnwrap(components.url)
    }

    /// Hands `url` to the running app as Launch Services does (not `app.open(_:)`, which starts a second instance; #185).
    private func openLink(_ url: URL) async throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.butitworks.percolator.debug")
        let bundleURL = try XCTUnwrap(running.first?.bundleURL, "the app isn't running")
        XCTAssertEqual(running.count, 1, "one instance of the app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await NSWorkspace.shared.open([url], withApplicationAt: bundleURL, configuration: configuration)
    }
}
