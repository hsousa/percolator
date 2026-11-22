import Foundation
import XCTest

/// Settings > Session naming (#209, #217) against the harness daemon: edits go through `host.setSetting`, so the
/// daemon's own `config.json` changes (the test only reads it).
final class SessionNamingSettingsUITests: PercolatorUITestCase {
    private func autoName() throws -> [String: Any] {
        let data = try Data(contentsOf: daemon.home.appending(path: "config.json"))
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        return (root["sessions"] as? [String: Any])?["autoName"] as? [String: Any] ?? [:]
    }

    /// `sessions.autoName.model` as a list: the daemon writes a one-entry list as a plain string.
    private func models() throws -> [String]? {
        let value = try autoName()["model"]
        if let one = value as? String { return [one] }
        return value as? [String]
    }

    /// The `pattern` of each `sessions.autoName.references` entry (the daemon writes `{"pattern": …}` objects).
    private func referencePatterns() throws -> [String]? {
        (try autoName()["references"] as? [[String: Any]])?.compactMap { $0["pattern"] as? String }
    }

    private func waitForEnabled(_ element: XCUIElement, _ enabled: Bool, _ message: String) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isEnabled == %@", NSNumber(value: enabled)), object: element
        )
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 20), .completed, message)
    }

    func testToggleAndAddingAModelWriteTheHostsConfig() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        openSettings(tab: "Session naming", pane: "session-naming-pane")

        // Naming is on by default; switching it off writes `sessions.autoName.enabled: false`.
        XCTAssertTrue(element("session-naming-enabled").waitForExistence(timeout: 10))
        waitForOn("session-naming-enabled", true)
        element("session-naming-enabled").click()
        _ = try await daemon.poll("autoName.enabled false in config.json", timeout: .seconds(10)) {
            try self.autoName()["enabled"] as? Bool == false ? true : nil
        }
        waitForOn("session-naming-enabled", false)

        // The default harness config holds the daemon's default list ["apple","cheapest"]: both built-ins start on.
        // Switching apple off drops it from the written list, switching it on appends it.
        let apple = element("session-naming-builtin-apple")
        XCTAssertTrue(apple.waitForExistence(timeout: 10))
        waitForOn("session-naming-builtin-apple", true)
        waitForOn("session-naming-builtin-cheapest", true)
        apple.click()
        _ = try await daemon.poll("apple dropped in config.json", timeout: .seconds(10)) {
            (try self.models()) == ["cheapest"] ? true : nil
        }
        waitForOn("session-naming-builtin-apple", false)
        waitForEnabled(apple, true, "the apple toggle stays disabled")
        apple.click()
        _ = try await daemon.poll("apple appended in config.json", timeout: .seconds(10)) {
            (try self.models()) == ["cheapest", "apple"] ? true : nil
        }
        waitForOn("session-naming-builtin-apple", true)

        // A model typed into the add field lands last in the list (display index 2: apple, cheapest, then the custom id).
        let field = element("session-naming-model-add")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("claude-haiku-4-5\r")
        _ = try await daemon.poll("model added in config.json", timeout: .seconds(10)) {
            (try self.models())?.last == "claude-haiku-4-5" ? true : nil
        }
        XCTAssertTrue(element("session-naming-model-remove-2").waitForExistence(timeout: 10))
        // Built-in rows have a toggle, never a remove button.
        XCTAssertFalse(element("session-naming-model-remove-0").exists)
        XCTAssertFalse(element("session-naming-model-remove-1").exists)

        // A duplicate is refused before sending: the alert shows and the config keeps its list.
        let before = try models()
        field.click()
        field.typeText("claude-haiku-4-5\r")
        XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 10), "no alert for the duplicate")
        XCTAssertEqual(try models(), before)
    }

    /// Built-ins switch off (dropped from the written list) and back on (appended); the last enabled one is refused.
    func testBuiltInTogglesWriteAndTheLastEnabledOneIsRefused() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        openSettings(tab: "Session naming", pane: "session-naming-pane")
        let apple = element("session-naming-builtin-apple")
        let cheapest = element("session-naming-builtin-cheapest")
        XCTAssertTrue(cheapest.waitForExistence(timeout: 10))
        waitForOn("session-naming-builtin-apple", true)
        waitForOn("session-naming-builtin-cheapest", true)

        // Apple off leaves cheapest as the only enabled entry.
        apple.click()
        _ = try await daemon.poll("apple dropped in config.json", timeout: .seconds(10)) {
            (try self.models()) == ["cheapest"] ? true : nil
        }
        waitForOn("session-naming-builtin-apple", false)

        // The only enabled entry cannot be switched off: an alert shows, the config keeps its list, the toggle snaps back.
        waitForEnabled(cheapest, true, "the cheapest toggle stays disabled")
        cheapest.click()
        XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 10), "no alert for the last model")
        app.sheets.firstMatch.buttons.firstMatch.click()
        XCTAssertEqual(try models(), ["cheapest"])
        waitForOn("session-naming-builtin-cheapest", true)

        // With apple back on (appended), cheapest can go.
        waitForEnabled(apple, true, "the apple toggle stays disabled")
        apple.click()
        _ = try await daemon.poll("apple appended in config.json", timeout: .seconds(10)) {
            (try self.models()) == ["cheapest", "apple"] ? true : nil
        }
        waitForEnabled(cheapest, true, "the cheapest toggle stays disabled")
        cheapest.click()
        _ = try await daemon.poll("cheapest dropped in config.json", timeout: .seconds(10)) {
            (try self.models()) == ["apple"] ? true : nil
        }
        waitForOn("session-naming-builtin-cheapest", false)
    }

    func testRemovingAModelWritesTheShorterList() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        openSettings(tab: "Session naming", pane: "session-naming-pane")
        let field = element("session-naming-model-add")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("claude-haiku-4-5\r")
        let withNew = try await daemon.poll("model added in config.json", timeout: .seconds(10)) {
            (try self.models())?.last == "claude-haiku-4-5" ? (try self.models()) : nil
        }
        XCTAssertGreaterThan(withNew.count, 1)
        // Display rows are apple (0), cheapest (1), then the custom id (2); built-in rows have no remove button.
        XCTAssertFalse(element("session-naming-model-remove-0").exists)
        XCTAssertFalse(element("session-naming-model-remove-1").exists)
        let remove = element("session-naming-model-remove-2")
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        remove.click()
        _ = try await daemon.poll("custom model removed in config.json", timeout: .seconds(10)) {
            (try self.models()) == Array(withNew.dropLast()) ? true : nil
        }
    }

    /// The SwiftUI text wiring: instructions commit on focus loss, a pattern on Return; remove and reorder buttons write.
    func testInstructionsPatternsAndReorderingWriteTheHostsConfig() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        openSettings(tab: "Session naming", pane: "session-naming-pane")

        // Instructions are committed when the editor loses focus (clicking the add-model field).
        let instructions = element("session-naming-instructions")
        XCTAssertTrue(instructions.waitForExistence(timeout: 10))
        instructions.click()
        instructions.typeText("Name sessions in German.")
        element("session-naming-model-add").click()
        _ = try await daemon.poll("instructions in config.json", timeout: .seconds(10)) {
            try self.autoName()["instructions"] as? String == "Name sessions in German." ? true : nil
        }

        // A pattern typed into the references field lands in the list on Return.
        let pattern = "(?<id>#\\d+)"
        let references = element("session-naming-references")
        XCTAssertTrue(references.waitForExistence(timeout: 10))
        references.click()
        references.typeText(pattern + "\r")
        _ = try await daemon.poll("reference in config.json", timeout: .seconds(10)) {
            try self.referencePatterns() == [pattern] ? true : nil
        }

        // Its remove button writes the empty list.
        let removeReference = element("session-naming-reference-remove-0")
        XCTAssertTrue(removeReference.waitForExistence(timeout: 10))
        waitForEnabled(removeReference, true, "the pattern's remove button stays disabled")
        removeReference.click()
        _ = try await daemon.poll("reference removed in config.json", timeout: .seconds(10)) {
            try self.referencePatterns()?.isEmpty == true ? true : nil
        }
        XCTAssertTrue(element("session-naming-reference-0").waitForNonExistence(timeout: 10))

        // Moving the first model down swaps it with the second.
        let addModel = element("session-naming-model-add")
        waitForEnabled(addModel, true, "the add-model field stays disabled")
        addModel.click()
        addModel.typeText("claude-haiku-4-5\r")
        let before = try await daemon.poll("custom model in config.json", timeout: .seconds(10)) {
            let models = try self.models()
            return models?.last == "claude-haiku-4-5" ? models : nil
        }
        let down = element("session-naming-model-0-down")
        XCTAssertTrue(down.waitForExistence(timeout: 10))
        waitForEnabled(down, true, "the first model's down button stays disabled")
        // Typing in the fields below scrolled the pane: the first row may sit under the title bar.
        clickScrolling("session-naming-model-0-down", in: "session-naming-pane", deltaY: 120)
        var swapped = before
        swapped.swapAt(0, 1)
        _ = try await daemon.poll("models reordered in config.json", timeout: .seconds(10)) {
            (try self.models()) == swapped ? true : nil
        }
    }

    /// A dropped remote host keeps the pane, read-only.
    func testADroppedRemoteHostIsReadOnly() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let remote = try await startRemoteDaemon()
        _ = try await remote.seed(projectName: "remote", sessions: ["remote-main"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        try await addAndPairRemote(remote, name: "Studio")
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))

        openSettings(tab: "Session naming", pane: "session-naming-pane")
        pickSettingsHost("Studio")
        let toggle = app.windows["com_apple_SwiftUI_Settings_window"].descendants(matching: .any)["session-naming-enabled"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        waitForEnabled(toggle, true, "a connected host's naming toggle is disabled")

        remote.kill()
        waitForEnabled(toggle, false, "a reconnecting host's naming toggle still takes edits")
        XCTAssertTrue(element("session-naming-pane").exists)
    }
}
