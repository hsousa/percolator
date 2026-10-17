import XCTest

/// Base class: a fresh daemon in a throwaway home per test, and an app launched against it.
class PercolatorUITestCase: XCTestCase {
    var daemon: TestDaemon!
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let daemon = try TestDaemon()
        self.daemon = daemon
        // Registered before `start`, so a daemon that starts and then fails to answer is still stopped and removed.
        addTeardownBlock { [weak self] in
            self?.app?.terminate()
            daemon.stop()
        }
        try await daemon.start()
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
}
