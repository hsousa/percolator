import XCTest

/// Settings > General > Remote host ports (#278). The Debug build's defaults: same-port off, any denied, fallback
/// `49200-49299`. Values persist in the Debug app's real defaults domain (shared with the developer's Percolator Dev on
/// the local lane), so the test snapshots the four keys first and puts them back exactly in teardown (absent → removed).
final class PortForwardSettingsUITests: PercolatorUITestCase {
    nonisolated private static let domain = "com.butitworks.percolator.debug"
    nonisolated private static let keys = ["portForward.samePort", "portForward.auto", "portForward.denied", "portForward.fallbackRange"]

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

    private func replace(_ id: String, with text: String) {
        let field = element(id)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(text)
    }

    private func text(of id: String) -> String {
        (element(id).value as? String) ?? ""
    }

    /// A checkbox's value as 0/1, whatever type XCUI reports it in (`NSNumber` or `String`).
    private func checked(_ id: String) -> Int? {
        let value = element(id).value
        if let number = value as? NSNumber { return number.intValue }
        return (value as? String).flatMap(Int.init)
    }

    private func waitForChecked(_ id: String, _ expected: Int, _ message: String) {
        let deadline = Date().addingTimeInterval(10)
        while checked(id) != expected, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertEqual(checked(id), expected, message)
    }

    private func waitForText(of id: String, _ expected: String, _ message: String) {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: element(id))
        XCTAssertEqual(XCTWaiter().wait(for: [match], timeout: 10), .completed, "\(message): \"\(text(of: id))\"")
    }

    func testPortForwardControlsStoreRejectAndRestore() async throws {
        let saved = Self.snapshot()
        addTeardownBlock { Self.restore(saved) }
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openSettings(tab: "General", pane: "settings-port-same-port")
        // Start from the build defaults whatever an earlier run left behind.
        element("settings-port-defaults").click()
        waitForChecked("settings-port-same-port", 0, "Debug default: same-port off")
        waitForText(of: "settings-port-fallback", "49200-49299", "Debug default fallback")
        XCTAssertFalse(element("settings-port-fallback-error").exists)

        element("settings-port-same-port").click()
        waitForChecked("settings-port-same-port", 1, "same-port on after the click")

        replace("settings-port-denied", with: "22, 5000-5100\n")
        waitForText(of: "settings-port-denied", "22, 5000-5100", "denied text")

        // An invalid fallback shows the error and the field goes back to the stored value.
        replace("settings-port-fallback", with: "banana\n")
        XCTAssertTrue(element("settings-port-fallback-error").waitForExistence(timeout: 5))
        waitForText(of: "settings-port-fallback", "49200-49299", "the previous value is kept")

        // Editing the field away from the stored text clears the error; editing back to it keeps it clear.
        replace("settings-port-fallback", with: "banana")
        waitUntilGone("settings-port-fallback-error")
        replace("settings-port-fallback", with: "49200-49299")
        XCTAssertFalse(element("settings-port-fallback-error").exists, "retyping the stored value stays clear")

        // An invalid one again, then a valid one clears the error.
        replace("settings-port-fallback", with: "banana\n")
        XCTAssertTrue(element("settings-port-fallback-error").waitForExistence(timeout: 5))
        replace("settings-port-fallback", with: "50000-50100\n")
        waitUntilGone("settings-port-fallback-error")
        waitForText(of: "settings-port-fallback", "50000-50100", "the valid fallback is shown")

        // The stored values survive closing and reopening Settings.
        closeSettings(pane: "settings-port-same-port")
        openSettings(tab: "General", pane: "settings-port-same-port")
        waitForChecked("settings-port-same-port", 1, "same-port stays on")
        waitForText(of: "settings-port-denied", "22, 5000-5100", "denied persists")
        waitForText(of: "settings-port-fallback", "50000-50100", "fallback persists")
        XCTAssertFalse(element("settings-port-fallback-error").exists)

        element("settings-port-defaults").click()
        waitForChecked("settings-port-same-port", 0, "Restore Defaults: same-port off again")
        waitForText(of: "settings-port-denied", "", "Restore Defaults: denied empty")
        waitForText(of: "settings-port-fallback", "49200-49299", "Restore Defaults: fallback")
    }
}
