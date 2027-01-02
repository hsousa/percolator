import PercolatorProtocol
import XCTest

/// The project Settings' Cleanup Rules (#1730): the sheet refuses a rule it can't write, then writes the list to the User
/// layer, and the row counts it.
final class CleanupRulesUITests: PercolatorUITestCase {
    func testAddingARuleWritesItAndTheRowCountsIt() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        let edit = element("settings-cleanup-edit")
        XCTAssertTrue(edit.waitForExistence(timeout: 10), "no Cleanup Rules row")
        edit.click()
        XCTAssertTrue(element("cleanup-rules-empty").waitForExistence(timeout: 10), "no empty sheet")
        element("cleanup-rules-add").click()
        let glob = element("cleanup-rule-glob-0")
        XCTAssertTrue(glob.waitForExistence(timeout: 5), "no rule row")
        glob.click()
        glob.typeText("build/reports/*")
        element("cleanup-rules-save").click()
        XCTAssertTrue(element("cleanup-rules-problem").waitForExistence(timeout: 5), "a rule without a limit was accepted")

        let keep = element("cleanup-rule-keep-0")
        keep.click()
        keep.typeText("5")
        element("cleanup-rules-save").click()
        XCTAssertTrue(element("cleanup-rules").waitForNonExistence(timeout: 10), "the sheet stays open after saving")
        let expected = ProjectSettingValue.rules([DisposableRule(glob: "build/reports/*", keep: 5)])
        _ = try await daemon.poll("the rule written", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.projects.first { $0.id == seed.project.id }?.settings?[.disposable].user == expected ? true : nil
            }
        }
        let counted = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "1 rule", "1 rule")
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: counted, object: element("settings-cleanup-count"))], timeout: 10), .completed)
    }

    /// #1734: a broad rule is taken, and the sheet says what it never deletes.
    func testTheSheetSaysWhatTheRulesSkip() async throws {
        let seed = try await daemon.seed(
            projectName: "demo", sessions: ["main"], committedFiles: [
                ".gitignore": ".e*\n", ".percolator.json": #"{"disk": {"disposable": [{"glob": ".e*", "olderThanDays": 9}]}}"#,
            ])
        try "TOKEN=1\n".write(to: seed.repo.appending(path: ".env.local"), atomically: true, encoding: .utf8)
        launchApp()
        openProjectSettings()
        let edit = element("settings-cleanup-edit")
        XCTAssertTrue(edit.waitForExistence(timeout: 10), "no Cleanup Rules row")
        edit.click()
        let skipped = element("cleanup-rules-skipped")
        XCTAssertTrue(skipped.waitForExistence(timeout: 10), "the sheet doesn't say what stays")
        let text = (skipped.value as? String) ?? ""
        XCTAssertTrue((text + skipped.label).contains(".env.local"), text)
    }
}
