import Foundation
import XCTest

/// Simulator services in Settings (#1323, ADR 0045): Build Queue's host defaults write `simulators.services.<id>` to the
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

    func testHostDefaultsWriteAndResetAndAProjectOverrideWins() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let global = daemon.home.appending(path: "config.json")
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        openSettings(tab: "Build queue", pane: "build-queue-pane")

        // Widgets: kept by default; switching it off writes the global layer.
        let widgets = element("sim-service-widgets")
        XCTAssertTrue(widgets.waitForExistence(timeout: 10), "no simulator services list")
        let builtIn = Self.isOn(widgets)
        clickScrolling("sim-service-widgets", in: "build-queue-pane", deltaY: -300)
        _ = try await daemon.poll("widgets in config.json", timeout: .seconds(10)) {
            self.services(in: global)?["widgets"] as? Bool == !builtIn ? true : nil
        }
        waitForOn("sim-service-widgets", !builtIn)
        waitForLabel("sim-service-widgets-origin", containing: "Set on this host")

        // Reset removes the key: the built-in default again.
        let reset = element("sim-service-widgets-reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 10), "no Reset for a host default")
        clickScrolling("sim-service-widgets-reset", in: "build-queue-pane", deltaY: -300)
        _ = try await daemon.poll("widgets gone from config.json", timeout: .seconds(10)) {
            self.services(in: global)?["widgets"] == nil ? true : nil
        }
        waitForOn("sim-service-widgets", builtIn)
        waitForLabel("sim-service-widgets-origin", containing: "Built-in default")
        XCTAssertFalse(element("sim-service-widgets-reset").exists, "Reset stays after resetting")
        app.typeKey("w", modifierFlags: .command)

        // The project's own value lands in its shared file and shows over the inherited one.
        openProjectSettings()
        let projectWidgets = element("sim-service-widgets")
        XCTAssertTrue(projectWidgets.waitForExistence(timeout: 15), "no project simulator services")
        waitForLabel("sim-service-widgets-origin", containing: "Inherited")
        clickScrolling("sim-service-widgets", in: "settings-surface", deltaY: -300)
        let shared = seed.repo.appending(path: ".percolator.json")
        _ = try await daemon.poll("widgets in .percolator.json", timeout: .seconds(10)) {
            self.services(in: shared)?["widgets"] as? Bool == !builtIn ? true : nil
        }
        waitForOn("sim-service-widgets", !builtIn)
        waitForLabel("sim-service-widgets-origin", containing: "This project")
        XCTAssertTrue(element("settings-sim-services-applies").waitForExistence(timeout: 10), "no note on when it applies")
        clickScrolling("sim-service-widgets-reset", in: "settings-surface", deltaY: -300)
        _ = try await daemon.poll("widgets gone from .percolator.json", timeout: .seconds(10)) {
            self.services(in: shared)?["widgets"] == nil ? true : nil
        }
        waitForOn("sim-service-widgets", builtIn)
    }
}
