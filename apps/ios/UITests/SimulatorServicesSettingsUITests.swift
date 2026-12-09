import XCTest

/// Simulator services in the host and project settings pages (#1324, ADR 0045; Mac twin `SimulatorServicesSettingsUITests`):
/// the host page's toggle sets the host default (Reset removes it); a project's override lands in its shared
/// `.percolator.json` and shows over the inherited value.
final class SimulatorServicesSettingsUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func isOn(_ toggle: XCUIElement) -> Bool {
        (toggle.value as? String) == "1"
    }

    /// Scrolls the form until `target` can be tapped.
    private func reveal(_ app: XCUIApplication, _ target: XCUIElement) {
        for _ in 0 ..< 12 where !(target.exists && target.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(target.isHittable, "\(target) never came on screen: \(app.debugDescription)")
    }

    private func tapSwitch(_ app: XCUIApplication, _ id: String) {
        let toggle = app.switches[id].firstMatch
        reveal(app, toggle)
        // The switch itself, not the row's label.
        let knob = toggle.switches.firstMatch
        (knob.exists ? knob : toggle).tap()
    }

    private func waitForOn(_ app: XCUIApplication, _ id: String, _ on: Bool) {
        let predicate = NSPredicate(format: "value == %@", on ? "1" : "0")
        let found = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: app.switches[id].firstMatch)], timeout: 10)
        XCTAssertEqual(found, .completed, "\(id) isn't \(on ? "on" : "off")")
    }

    private func waitForLabel(_ app: XCUIApplication, _ id: String, containing text: String) {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let target = element(app, id)
        let found = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: target)], timeout: 10)
        XCTAssertEqual(found, .completed, "\(id) doesn't say \(text): \(target.label)")
    }

    /// `widgets` in the shared file now; nil = absent (or no file).
    private func sharedWidgets(_ fixture: Fixture) async -> Bool? {
        guard let text = try? await harness.readFile(fixture, project: "demo", path: ".percolator.json"),
              let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return nil }
        return ((json["simulators"] as? [String: Any])?["services"] as? [String: Any])?["widgets"] as? Bool
    }

    private func pollShared(_ fixture: Fixture, _ expected: Bool?) async throws {
        var value = await sharedWidgets(fixture)
        for _ in 0 ..< 40 where value != expected {
            try await Task.sleep(for: .milliseconds(250))
            value = await sharedWidgets(fixture)
        }
        XCTAssertEqual(value, expected, "widgets in .percolator.json")
    }

    func testHostDefaultsWriteAndResetAndAProjectOverrideWins() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(hostStatus(app, containing: "Connected").waitForExistence(timeout: 30), app.debugDescription)
        app.buttons["shell.settings"].tap()
        let hostRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "settings.host-")).firstMatch
        XCTAssertTrue(hostRow.waitForExistence(timeout: 5), app.debugDescription)
        hostRow.tap()
        XCTAssertTrue(element(app, "host-settings").waitForExistence(timeout: 5), app.debugDescription)

        let servicesRow = element(app, "host-settings-sim-services")
        reveal(app, servicesRow)
        servicesRow.tap()
        XCTAssertTrue(element(app, "host-sim-services").waitForExistence(timeout: 5), app.debugDescription)

        // Widgets: the host default flips and says it's set on the host.
        let widgets = app.switches["sim-service-widgets"].firstMatch
        XCTAssertTrue(widgets.waitForExistence(timeout: 10), "no simulator services list: \(app.debugDescription)")
        let builtIn = isOn(widgets)
        tapSwitch(app, "sim-service-widgets")
        waitForOn(app, "sim-service-widgets", !builtIn)
        waitForLabel(app, "sim-service-widgets-origin", containing: "Changed on this host")

        // Turning the group off and on again turns on a part switched off before.
        let part = "sim-service-widgets.liveactivities"
        tapSwitch(app, part)
        waitForOn(app, part, false)
        for _ in 0 ..< 4 where !app.switches["sim-service-widgets"].firstMatch.isHittable { app.swipeDown() }
        tapSwitch(app, "sim-service-widgets")
        waitForOn(app, "sim-service-widgets", false)
        tapSwitch(app, "sim-service-widgets")
        waitForOn(app, part, true)
        for _ in 0 ..< 4 where !app.switches["sim-service-widgets"].firstMatch.isHittable { app.swipeDown() }

        // Reset: the built-in default again, and no Reset.
        let reset = element(app, "sim-service-widgets-reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 10), "no Reset for a host default")
        reveal(app, reset)
        reset.tap()
        waitForOn(app, "sim-service-widgets", builtIn)
        XCTAssertTrue(element(app, "sim-service-widgets-reset").waitForNonExistence(timeout: 10), "Reset stays after resetting")

        // The project's own value lands in its shared file and shows over the inherited one.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let projectRow = element(app, "host-settings-project-demo")
        for _ in 0 ..< 12 where !(projectRow.exists && projectRow.isHittable) { app.swipeDown() }
        projectRow.tap()
        XCTAssertTrue(element(app, "project-settings").waitForExistence(timeout: 5), app.debugDescription)
        let projectServices = element(app, "project-settings-sim-services")
        reveal(app, projectServices)
        projectServices.tap()
        let projectWidgets = app.switches["sim-service-widgets"].firstMatch
        XCTAssertTrue(projectWidgets.waitForExistence(timeout: 15), "no project simulator services: \(app.debugDescription)")
        tapSwitch(app, "sim-service-widgets")
        try await pollShared(fixture, !builtIn)
        waitForOn(app, "sim-service-widgets", !builtIn)
        waitForLabel(app, "sim-service-widgets-origin", containing: "Set by this project")
        let useHost = element(app, "sim-service-widgets-reset")
        reveal(app, useHost)
        useHost.tap()
        try await pollShared(fixture, nil)
        waitForOn(app, "sim-service-widgets", builtIn)
        // Each change says when it applies, above the rows: a lazy form only has it once scrolled to.
        for _ in 0 ..< 12 where !element(app, "project-sim-services-applies").exists { app.swipeDown() }
        XCTAssertTrue(element(app, "project-sim-services-applies").exists, "no note on when it applies")
    }
}
