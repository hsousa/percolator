import PercolatorProtocol
import XCTest

/// Settings > General's browsers for the issue extension (#1709), over stand-in folders in the test's home: no real browser's.
final class IssueExtensionSettingsUITests: PercolatorUITestCase {
    private var helium: URL { daemon.home.appending(path: "browsers/net.imput.helium") }
    private var registration: URL { helium.appending(path: "NativeMessagingHosts/com.butitworks.percolator.debug.issues.json") }

    func testABrowserIsTurnedOnAndOff() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try FileManager.default.createDirectory(at: helium, withIntermediateDirectories: true)
        launchApp()
        openSettings(tab: "General", pane: "settings-provider-badge")
        XCTAssertTrue(element("settings-issue-extension-safari-open").waitForExistence(timeout: 10), "Safari isn't listed (#1710)")
        XCTAssertTrue(element("settings-issue-extension-status-safari").exists, "nothing says whether Safari's extension is on")
        let toggle = element("settings-issue-extension-helium")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "no switch for an installed browser")
        XCTAssertFalse(element("settings-issue-extension-vivaldi").exists, "a browser that isn't installed is listed")
        XCTAssertFalse(element("settings-issue-extension-reveal").exists, "the steps show before a browser is on")
        XCTAssertFalse(FileManager.default.fileExists(atPath: registration.path), "written before the switch")

        toggle.click()
        XCTAssertTrue(element("settings-issue-extension-status-helium").waitForExistence(timeout: 10), "no status")
        XCTAssertTrue(element("settings-issue-extension-reveal").waitForExistence(timeout: 5), "nothing says what to load")
        let written = try String(contentsOf: registration, encoding: .utf8)
        XCTAssertTrue(written.contains("percolator-issue-link"), written)

        toggle.click()
        waitUntilGone("settings-issue-extension-reveal")
        XCTAssertFalse(FileManager.default.fileExists(atPath: registration.path), "left behind")
    }
}
