import PercolatorProtocol
import XCTest

/// The Settings scope column (#249) on a git project: a value moves User -> Shared -> override -> Shared -> Default,
/// checked on screen (the scope button's value), in the two repo config files and in the daemon's snapshot. Effort is
/// the setting: a Shared value of it needs no trust (a Shared permission mode does). A non-git project (no scope
/// column) isn't covered: the harness only seeds git repositories.
final class ScopeUITests: PercolatorUITestCase {
    private let button = "settings-scope-agent-effort"

    private func fileText(_ name: String, in repo: URL) -> String {
        (try? String(contentsOf: repo.appending(path: name), encoding: .utf8)) ?? ""
    }

    /// Waits until the scope button's value is `value`.
    private func expectScope(_ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "value == %@", value)
        let wait = XCTNSPredicateExpectation(predicate: predicate, object: element(button))
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 10), .completed,
                       "the scope is \(String(describing: element(button).value)), not \(value)", file: file, line: line)
    }

    /// Waits until the two files' text satisfies `check` (the daemon edits them after the click).
    private func expectFiles(_ what: String, in repo: URL, _ check: (_ local: String, _ shared: String) -> Bool) async throws {
        _ = try await daemon.poll(what, timeout: .seconds(10)) { () -> Bool? in
            check(self.fileText(".percolator.local.json", in: repo), self.fileText(".percolator.json", in: repo)) ? true : nil
        }
    }

    /// Waits until the daemon holds `user` and `shared` effort values (nil: none).
    private func expectDaemon(_ project: Project, user: String?, shared: String?) async throws {
        _ = try await daemon.poll("effort user=\(user ?? "-") shared=\(shared ?? "-")", timeout: .seconds(10)) { () -> Bool? in
            try await self.daemon.withConnection { _, welcome in
                let entry = welcome.snapshot.projects.first { $0.id == project.id }?.settings?[.effort]
                return entry?.user?.stringValue == user && entry?.shared?.stringValue == shared ? true : nil
            }
        }
    }

    private func pickEffort(_ title: String) {
        let picker = element("settings-default-effort")
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "no effort picker")
        picker.click()
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the effort picker has no \(title)")
        item.click()
    }

    private func chooseScopeItem(_ suffix: String) {
        let scope = element(button)
        XCTAssertTrue(scope.waitForExistence(timeout: 10), "no scope button")
        scope.click()
        let item = element("\(button)-\(suffix)")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the scope menu has no \(suffix)")
        item.click()
    }

    func testAValueMovesThroughUserSharedOverrideAndDefault() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        expectScope("default")

        // 1. A picked value lands in the User file.
        pickEffort("High")
        expectScope("user")
        try await expectFiles("effort in the local file", in: seed.repo) { local, shared in
            local.contains("effort") && local.contains("high") && !shared.contains("effort")
        }
        try await expectDaemon(seed.project, user: "high", shared: nil)

        // 2. Shared moves it to the repo file, out of the local one.
        chooseScopeItem("shared")
        expectScope("shared")
        try await expectFiles("effort moved to the shared file", in: seed.repo) { local, shared in
            shared.contains("effort") && shared.contains("high") && !local.contains("effort")
        }
        try await expectDaemon(seed.project, user: nil, shared: "high")
        XCTAssertFalse(element("\(button)-needs-trust").exists, "a Shared effort asks for trust")

        // 3. A different value while Shared holds one is an override, with its line.
        pickEffort("Low")
        expectScope("override")
        XCTAssertTrue(element("settings-scope-share-agent-effort").waitForExistence(timeout: 10), "no Share this value on the override line")
        XCTAssertTrue(element("settings-scope-revert-agent-effort").exists, "no Revert to Shared on the override line")
        try await expectFiles("override in the local file", in: seed.repo) { local, shared in
            local.contains("low") && shared.contains("high")
        }
        try await expectDaemon(seed.project, user: "low", shared: "high")

        // 4. Revert drops the override.
        element("settings-scope-revert-agent-effort").click()
        expectScope("shared")
        waitUntilGone("settings-scope-revert-agent-effort")
        try await expectFiles("override removed", in: seed.repo) { local, shared in
            !local.contains("effort") && shared.contains("high")
        }
        try await expectDaemon(seed.project, user: nil, shared: "high")

        // Override again, then the line's Share this value makes Low the Shared one.
        pickEffort("Low")
        expectScope("override")
        element("settings-scope-share-agent-effort").click()
        expectScope("shared")
        try await expectFiles("Low shared", in: seed.repo) { local, shared in
            !local.contains("effort") && shared.contains("low") && !shared.contains("high")
        }
        try await expectDaemon(seed.project, user: nil, shared: "low")

        // 5. Reset to Default empties both files.
        chooseScopeItem("reset")
        expectScope("default")
        try await expectFiles("both files without effort", in: seed.repo) { local, shared in
            !local.contains("effort") && !shared.contains("effort")
        }
        try await expectDaemon(seed.project, user: nil, shared: nil)
    }
}
