import XCTest

/// Settings > General > Terminal font (#125): `settings-terminal-font-family` picker and `settings-terminal-font-size`
/// stepper. The values live in the Debug app's real defaults domain (shared with the developer's Percolator Dev on the
/// local lane), so the test snapshots both keys first and puts them back exactly in teardown (absent -> removed).
final class TerminalFontUITests: PercolatorUITestCase {
    nonisolated private static let domain = "com.butitworks.percolator.debug"
    nonisolated private static let keys = ["terminalFontFamily", "terminalFontSize"]

    /// Each key's value as plist data (Sendable for the teardown block); nil = absent.
    nonisolated private static func snapshot() -> [String: Data?] {
        let defaults = UserDefaults(suiteName: domain)
        var saved: [String: Data?] = [:]
        for key in keys {
            saved[key] = defaults?.object(forKey: key).flatMap {
                try? PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0)
            }
        }
        return saved
    }

    nonisolated private static func restore(_ saved: [String: Data?]) {
        let defaults = UserDefaults(suiteName: domain)
        for key in keys {
            let value = (saved[key] ?? nil).flatMap {
                try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil)
            }
            if let value { defaults?.set(value, forKey: key) } else { defaults?.removeObject(forKey: key) }
        }
    }

    func testFontSizeAndFamilyControlsReflectValuesAndTheTerminalSurvives() async throws {
        let saved = Self.snapshot()
        addTeardownBlock { Self.restore(saved) }
        for key in Self.keys { UserDefaults(suiteName: Self.domain)?.removeObject(forKey: key) }
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "a"])
        launchApp()
        XCTAssertTrue(element("session-row-a").waitForExistence(timeout: 20))
        element("session-row-a").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(element("terminal-surface").waitForExistence(timeout: 30))

        openSettings(tab: "General", pane: "settings-terminal-font-size")
        XCTAssertTrue(app.staticTexts["Size: 13 pt"].waitForExistence(timeout: 5), "default size 13")
        // The stepper element is just its 22x26 arrow pair; the upper half increments.
        let stepper = element("settings-terminal-font-size")
        XCTAssertTrue(stepper.waitForExistence(timeout: 5), "no stepper")
        let increment = stepper.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        increment.click()
        increment.click()
        XCTAssertTrue(app.staticTexts["Size: 15 pt"].waitForExistence(timeout: 5), "size 15 after two increments")

        element("settings-terminal-font-family").click()
        let menlo = app.menuItems["Menlo"]
        XCTAssertTrue(menlo.waitForExistence(timeout: 5), "Menlo is not offered")
        menlo.click()
        let family = element("settings-terminal-font-family")
        let shown = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@ OR label == %@", "Menlo", "Menlo"), object: family)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 10), .completed, "family picker does not show Menlo")
        closeSettings(pane: "settings-terminal-font-size")

        // The terminal stays rendered after the font changed (⌘W would close the whole window, so it is not closed).
        XCTAssertTrue(element("terminal-surface").waitForExistence(timeout: 30))
    }
}
