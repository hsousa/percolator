import AppKit
import PercolatorProtocol
import XCTest

/// `percolator-dev://open?remote=…` (#1411): one project holding the remote is shown; several open the picker (every
/// time); none opens Add Project on the only host, ready to clone it (#1726).
final class RemoteURLUITests: PercolatorUITestCase {
    func testOneMatchShowsTheProject() async throws {
        _ = try await daemon.seed(projectName: "demo", remotes: ["origin": "git@github.com:acme/demo.git"])
        _ = try await daemon.seed(projectName: "other", remotes: ["origin": "git@github.com:acme/other.git"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        try await openLink("https://github.com/acme/demo/issues/7")
        waitForWindowTitle("demo", timeout: 20)
        XCTAssertTrue(element("project-page").waitForExistence(timeout: 10), "the link didn't open the project page")
        XCTAssertFalse(element("add-host-link").exists, "a remote link never opens Add Host")
    }

    func testSeveralMatchesAskEveryTime() async throws {
        _ = try await daemon.seed(projectName: "demo", remotes: ["origin": "git@github.com:acme/demo.git"])
        _ = try await daemon.seed(projectName: "fork", remotes: ["origin": "git@github.com:me/demo.git", "upstream": "https://github.com/acme/demo"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        for name in ["fork", "demo"] {
            try await openLink("acme/demo")
            let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'palette-row-remote-match:'"))
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20), "the picker didn't open")
            XCTAssertEqual(rows.count, 2, "both projects holding the remote are offered")
            let row = rows.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            XCTAssertTrue(row.exists, "no row for \(name)")
            row.click()
            app.typeKey(.return, modifierFlags: [])
            waitForWindowTitle(name, timeout: 20)
            XCTAssertTrue(element("project-page").waitForExistence(timeout: 10))
        }
    }

    func testNoMatchOffersToCloneIt() async throws {
        _ = try await daemon.seed(projectName: "demo", remotes: ["origin": "git@github.com:acme/demo.git"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        try await openLink("gitlab.com/acme/elsewhere")
        let address = element("palette-clone-address")
        XCTAssertTrue(address.waitForExistence(timeout: 20), "no match didn't open Add Project on Clone")
        XCTAssertEqual(address.value as? String, "https://gitlab.com/acme/elsewhere")
    }

    /// Hands the remote link to the running app as Launch Services does (not `app.open(_:)`, a second instance; #185).
    private func openLink(_ remote: String) async throws {
        var components = URLComponents()
        components.scheme = "percolator-dev"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "remote", value: remote)]
        let url = try XCTUnwrap(components.url)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.butitworks.percolator.debug")
        let bundleURL = try XCTUnwrap(running.first?.bundleURL, "the app isn't running")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await NSWorkspace.shared.open([url], withApplicationAt: bundleURL, configuration: configuration)
    }
}
