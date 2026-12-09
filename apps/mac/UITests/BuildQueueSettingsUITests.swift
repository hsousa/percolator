import Foundation
import XCTest

/// Settings > Build queue (#285) against the harness daemon: edits go through `host.setSetting`, so the daemon's own
/// config files change (the test only reads them).
final class BuildQueueSettingsUITests: PercolatorUITestCase {
    private func globalConfig() throws -> [String: Any] {
        let data = try Data(contentsOf: daemon.home.appending(path: "config.json"))
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    private func slotConfig() -> [String: Any]? {
        guard let data = try? Data(contentsOf: daemon.slotHome.appending(path: "v1/config.json")) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func poolBudget(_ pool: String) -> Int? {
        guard let pools = slotConfig()?["pools"] as? [String: Any], let entry = pools[pool] as? [String: Any] else { return nil }
        return entry["budget"] as? Int
    }

    private func budgetPicker(_ pool: String = "xcode") -> XCUIElement {
        app.popUpButtons.matching(identifier: "build-queue-budget-\(pool)").firstMatch
    }

    private func waitForEnabled(_ element: XCUIElement, _ enabled: Bool, _ message: String) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isEnabled == %@", NSNumber(value: enabled)), object: element
        )
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 20), .completed, message)
    }

    func testShimsToggleAndBudgetPickerWriteTheHostsConfig() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        guard case let .worktree(path, _, _, _) = seed.sessions[1].workspace else {
            return XCTFail("the seeded session isn't a worktree")
        }
        // The daemon reports a pool (and the pane its budget picker) once a job used it.
        _ = try daemon.enqueueSlot(worktree: path, label: "build", admitted: true)
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        openSettings(tab: "Build queue", pane: "build-queue-pane")

        // Shims are on by default; switching them off writes `xcslot.shims: false` to the host's config.json.
        let shims = element("build-queue-shims")
        XCTAssertTrue(shims.waitForExistence(timeout: 10))
        waitForOn("build-queue-shims", true)
        XCTAssertTrue(element("build-queue-user-shims").exists)
        shims.click()
        _ = try await daemon.poll("xcslot.shims false in config.json", timeout: .seconds(10)) {
            ((try? self.globalConfig())?["xcslot"] as? [String: Any])?["shims"] as? Bool == false ? true : nil
        }
        waitForOn("build-queue-shims", false)

        // The per-session simulator settings (#1021), on their own pane: the minutes field writes, and isolation off disables it.
        openSettings(tab: "Simulators", pane: "simulators-pane")
        let idle = element("build-queue-sim-idle")
        XCTAssertTrue(idle.waitForExistence(timeout: 10))
        XCTAssertEqual(idle.value as? String, "20")
        idle.click()
        idle.typeKey("a", modifierFlags: .command)
        idle.typeText("45\r")
        _ = try await daemon.poll("45 idle minutes in config.json", timeout: .seconds(10)) {
            ((try? self.globalConfig())?["xcslot"] as? [String: Any])?["simIdleShutdownMinutes"] as? Int == 45 ? true : nil
        }
        waitForOn("build-queue-sim-isolation", true)
        element("build-queue-sim-isolation").click()
        _ = try await daemon.poll("xcslot.simIsolation false in config.json", timeout: .seconds(10)) {
            ((try? self.globalConfig())?["xcslot"] as? [String: Any])?["simIsolation"] as? Bool == false ? true : nil
        }
        waitForOn("build-queue-sim-isolation", false)
        waitForEnabled(element("build-queue-sim-idle"), false, "the minutes field takes edits with isolation off")

        // The Xcode pool's budget changes in the slot home's config.json.
        openSettings(tab: "Build queue", pane: "build-queue-pane")
        let picker = budgetPicker()
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.click()
        // An option near the current one: the pop-up sits low in the pane, so far items need the menu scrolled.
        let item = app.menuItems["3"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no budget option 3")
        item.click()
        _ = try await daemon.poll("xcode budget 3 in the slot config", timeout: .seconds(10)) {
            self.poolBudget("xcode") == 3 ? true : nil
        }

        // Cores per build (#1299) writes beside the budgets.
        let cores = app.popUpButtons.matching(identifier: "build-queue-cores").firstMatch
        XCTAssertTrue(cores.waitForExistence(timeout: 10))
        // Below the fold: a click on its covered frame would land on the window edge.
        element("build-queue-pane").scroll(byDeltaX: 0, deltaY: -300)
        cores.click()
        let share = app.menuItems["Even share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5), "no Even share option")
        share.click()
        _ = try await daemon.poll("coresPerBuild fair in the slot config", timeout: .seconds(10)) {
            self.slotConfig()?["coresPerBuild"] as? String == "fair" ? true : nil
        }
    }

    /// A remote host's Build queue pane (picked in Settings); when it drops the pane stays, read-only.
    func testRemoteHostFooterLinkOpensItsPaneAndADroppedHostIsReadOnly() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let remote = try await startRemoteDaemon()
        let remoteSeed = try await remote.seed(projectName: "remote", sessions: ["remote-main", "remote-feature"])
        guard case let .worktree(path, _, _, _) = remoteSeed.sessions[1].workspace else {
            return XCTFail("the remote's session isn't a worktree")
        }
        // A running job makes the remote report a pool the footer card can show.
        _ = try remote.enqueueSlot(worktree: path, project: "remote", label: "build", admitted: true)

        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        try await addAndPairRemote(remote, name: "Studio")
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))

        openSettings(tab: "Build queue", pane: "build-queue-pane")
        let hostPicker = element("settings-host-picker")
        XCTAssertTrue(hostPicker.waitForExistence(timeout: 10))
        hostPicker.click()
        let studio = app.menuItems["Studio"].firstMatch
        XCTAssertTrue(studio.waitForExistence(timeout: 5), "the host picker lists no Studio")
        studio.click()
        XCTAssertEqual(element("settings-host-picker").value as? String, "Studio")
        let shims = app.windows["com_apple_SwiftUI_Settings_window"].descendants(matching: .any)["build-queue-shims"]
        XCTAssertTrue(shims.waitForExistence(timeout: 10))
        waitForEnabled(shims, true, "a connected host's shims toggle is disabled")
        let picker = budgetPicker()
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "the remote reports no xcode pool")
        waitForEnabled(picker, true, "a connected host's budget picker is disabled")

        // Studio drops while its pane shows: the pane stays, its controls refuse edits.
        remote.kill()
        waitForEnabled(shims, false, "a reconnecting host's shims toggle still takes edits")
        waitForEnabled(picker, false, "a reconnecting host's budget picker still takes edits")
        XCTAssertTrue(element("build-queue-pane").exists)
    }
}
