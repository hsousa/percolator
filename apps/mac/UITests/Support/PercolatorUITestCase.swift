import XCTest

/// Base class: a fresh daemon in a throwaway home per test, and an app launched against it.
class PercolatorUITestCase: XCTestCase {
    /// Holds the launched app for the teardown block (which can't capture the test case: it isn't Sendable).
    private final class AppBox: @unchecked Sendable {
        var app: XCUIApplication?
    }

    private let launched = AppBox()
    var daemon: TestDaemon!
    var app: XCUIApplication! {
        get { launched.app }
        set { launched.app = newValue }
    }

    /// The app's own daemon (This Mac); a suite overrides it to turn remote access on.
    func makeDaemon() throws -> TestDaemon { try TestDaemon() }

    override func setUp() async throws {
        continueAfterFailure = false
        let daemon = try makeDaemon()
        self.daemon = daemon
        // Registered before `start`, so a daemon that starts and then fails to answer is still stopped and removed.
        addTeardownBlock { [launched] in
            launched.app?.terminate()
            daemon.stop()
        }
        try await daemon.start()
    }

    /// A second daemon, standing in for another Mac: remote access on (a free loopback port) and its own host id, so
    /// the app (launched against `daemon`) can add it as a remote host at `remoteURL`. Stopped and removed at teardown.
    func startRemoteDaemon(hostID: String = "uitest-remote") async throws -> TestDaemon {
        let remote = try TestDaemon(remotePort: TestDaemon.freeLoopbackPort(), hostID: hostID)
        addTeardownBlock { remote.stop() }
        try await remote.start()
        try await remote.waitUntilListening()
        return remote
    }

    func launchApp(extraArguments: [String] = []) {
        app = XCUIApplication()
        app.launchEnvironment["PERCOLATOR_HOME"] = daemon.home.path
        app.launchArguments += ["-UITesting", "-SkipDaemonRegistration"] + extraArguments
        app.launch()
    }

    /// Any element with this accessibility identifier.
    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Opens Settings (⌘,) on `tab` (its toolbar button: "Accounts", "Hosts", "Devices") and waits for `pane`.
    @MainActor func openSettings(tab: String, pane: String) {
        app.typeKey(",", modifierFlags: .command)
        let toolbarButton = app.toolbars.buttons[tab].firstMatch
        let button = toolbarButton.waitForExistence(timeout: 10) ? toolbarButton : app.buttons[tab].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no Settings tab named \(tab)")
        button.click()
        XCTAssertTrue(element(pane).waitForExistence(timeout: 10))
    }
}
