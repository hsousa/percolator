import Foundation
import XCTest

/// Simulator services in Settings (#1323, ADR 0045): the host defaults (Settings > Simulators) write `simulators.services.<id>` to the
/// host's `config.json` (Reset removes it); a project's override lands in its shared `.percolator.json` and shows as such.
final class SimulatorServicesSettingsUITests: PercolatorUITestCase {
    private func services(in file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (json["simulators"] as? [String: Any])?["services"] as? [String: Any]
    }

    private func waitForLabel(_ identifier: String, containing text: String, timeout: TimeInterval = 10) {
        let target = element(identifier)
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let found = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: target)], timeout: timeout)
        XCTAssertEqual(found, .completed, "\(identifier) doesn't say \(text): \(target.label)")
    }

    /// #1612: both rows write `simulators.muteDuringTests`: the host's to `config.json`, the project's to the User layer.
    func testMuteDuringTestRunsWritesForTheHostAndTheProject() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        func mutes(_ file: URL) -> Bool? {
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return (json["simulators"] as? [String: Any])?["muteDuringTests"] as? Bool
        }
        let global = daemon.home.appending(path: "config.json")
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        openSettings(tab: "Simulators", pane: "simulators-pane")
        waitForOn("simulators-mute-tests", true)
        clickScrolling("simulators-mute-tests", in: "simulators-pane", deltaY: -300)
        _ = try await daemon.poll("muteDuringTests false in config.json", timeout: .seconds(10)) { mutes(global) == false ? true : nil }
        waitForOn("simulators-mute-tests", false)
        app.typeKey("w", modifierFlags: .command)

        // The project inherits the host's off, and its own on wins.
        openProjectSettings()
        clickScrolling("settings-sim-mute", in: "settings-surface", deltaY: -500)
        let mine = seed.repo.appending(path: ".percolator.local.json")
        _ = try await daemon.poll("muteDuringTests true in .percolator.local.json", timeout: .seconds(10)) { mutes(mine) == true ? true : nil }
        waitForOn("settings-sim-mute", true)
        XCTAssertEqual(mutes(global), false)
    }

    func testHostDefaultsWriteAndResetAndAProjectOverrideWins() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let global = daemon.home.appending(path: "config.json")
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        openSettings(tab: "Simulators", pane: "simulators-pane")
        element("simulator-services-link").click()
        XCTAssertTrue(element("simulator-services-page").waitForExistence(timeout: 10), "no services page")

        // Widgets: off by default, its parts hidden; switching it on writes the global layer and shows them.
        let widgets = element("sim-service-widgets")
        XCTAssertTrue(widgets.waitForExistence(timeout: 10), "no simulator services list")
        let builtIn = Self.isOn(widgets)
        XCTAssertFalse(builtIn, "the test expects widgets off by default")
        XCTAssertFalse(element("sim-service-widgets.liveactivities").exists, "parts of an off group show")
        clickScrolling("sim-service-widgets", in: "simulator-services-page", deltaY: -300)
        _ = try await daemon.poll("widgets in config.json", timeout: .seconds(10)) {
            self.services(in: global)?["widgets"] as? Bool == true ? true : nil
        }
        waitForOn("sim-service-widgets", true)
        waitForLabel("sim-service-widgets-origin", containing: "Changed on this host")

        // Turning the group off and on again turns on a part switched off before.
        XCTAssertTrue(element("sim-service-widgets.liveactivities").waitForExistence(timeout: 10), "no parts for an on group")
        clickScrolling("sim-service-widgets.liveactivities", in: "simulator-services-page", deltaY: -300)
        waitForOn("sim-service-widgets.liveactivities", false)
        clickScrolling("sim-service-widgets", in: "simulator-services-page", deltaY: 300)
        waitForOn("sim-service-widgets", false)
        clickScrolling("sim-service-widgets", in: "simulator-services-page", deltaY: 300)
        waitForOn("sim-service-widgets", true)
        waitForOn("sim-service-widgets.liveactivities", true)

        // Reset removes the key: the built-in default again.
        let reset = element("sim-service-widgets-reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 10), "no Reset for a host default")
        clickScrolling("sim-service-widgets-reset", in: "simulator-services-page", deltaY: -300)
        _ = try await daemon.poll("widgets gone from config.json", timeout: .seconds(10)) {
            self.services(in: global)?["widgets"] == nil ? true : nil
        }
        waitForOn("sim-service-widgets", builtIn)
        XCTAssertFalse(element("sim-service-widgets-reset").exists, "Reset stays after resetting")
        app.typeKey("w", modifierFlags: .command)

        // The project's own value lands in its shared file and shows over the inherited one.
        openProjectSettings()
        clickScrolling("settings-sim-services-link", in: "settings-surface", deltaY: -500)
        let projectWidgets = element("sim-service-widgets")
        XCTAssertTrue(projectWidgets.waitForExistence(timeout: 15), "no project simulator services")
        clickScrolling("sim-service-widgets", in: "settings-sim-services-page", deltaY: -300)
        let shared = seed.repo.appending(path: ".percolator.json")
        _ = try await daemon.poll("widgets in .percolator.json", timeout: .seconds(10)) {
            self.services(in: shared)?["widgets"] as? Bool == !builtIn ? true : nil
        }
        waitForOn("sim-service-widgets", !builtIn)
        waitForLabel("sim-service-widgets-origin", containing: "Set by this project")
        XCTAssertTrue(element("settings-sim-services-applies").waitForExistence(timeout: 10), "no note on when it applies")
        clickScrolling("sim-service-widgets-reset", in: "settings-sim-services-page", deltaY: -300)
        _ = try await daemon.poll("widgets gone from .percolator.json", timeout: .seconds(10)) {
            self.services(in: shared)?["widgets"] == nil ? true : nil
        }
        waitForOn("sim-service-widgets", builtIn)
    }
}
