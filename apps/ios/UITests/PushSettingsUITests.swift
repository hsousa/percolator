import XCTest

/// Settings ▸ Notifications, push (#1128): the switches reach the paired host's `push.register`/`push.unregister`.
/// Under `-UITesting` a stand-in token and relay give the device id; the host is the harness's real daemon, so a row
/// reading "Notifications on" is that daemon's acceptance.
final class PushSettingsUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func prefixed(_ app: XCUIApplication, _ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    /// Scrolls the form until `target` is hittable: down first, then back up (it may be above what shows).
    private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        var swipes = 0
        while !target.isHittable, swipes < 8 {
            app.swipeUp()
            swipes += 1
        }
        while !target.isHittable, swipes < 16 {
            app.swipeDown()
            swipes += 1
        }
    }

    private func waitForValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 15) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    func testTheSwitchesReachTheHost() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(hostStatus(app, containing: "Connected").waitForExistence(timeout: 30))
        app.buttons["shell.settings"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))

        let master = app.switches["settings.push.enabled"]
        XCTAssertTrue(master.waitForExistence(timeout: 5))
        XCTAssertEqual(master.value as? String, "1", "push is on by default")
        // Terminal alerts start off; the other groups on. Below Settings ▸ Hosts' rows (#1099): revealed first, and read
        // before the host rows further down scroll them away.
        let needsYou = app.switches["settings.push.group.needsYou"]
        reveal(needsYou, in: app)
        XCTAssertEqual(needsYou.value as? String, "1")
        let terminal = app.switches["settings.push.group.terminal"]
        reveal(terminal, in: app)
        XCTAssertEqual(terminal.value as? String, "0")
        let status = prefixed(app, "settings.push.host-status-")
        reveal(status, in: app)
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue(status, "Notifications on"), "the host never accepted push.register: \(status.debugDescription)")

        // Mute the host: registered again, muted.
        let hostSwitch = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'settings.push.host-'")).firstMatch
        reveal(hostSwitch, in: app)
        XCTAssertEqual(hostSwitch.value as? String, "1")
        hostSwitch.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(hostSwitch, "0"))
        XCTAssertTrue(waitForValue(status, "Notifications on"), "the muted registration wasn't accepted")

        // A kind group on: registered again.
        reveal(terminal, in: app)
        terminal.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(terminal, "1"))
        XCTAssertTrue(waitForValue(status, "Notifications on"))

        // Master off: push.unregister, the host's push status goes; the kind groups stay (#438: they also choose what
        // notifies while the app is open).
        while !master.isHittable { app.swipeDown() }
        master.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(master, "0"))
        XCTAssertTrue(status.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.switches["settings.push.group.needsYou"].exists)
        // On again: registered again.
        master.switches.firstMatch.tap()
        reveal(status, in: app)
        XCTAssertTrue(waitForValue(status, "Notifications on"))
    }
}
