import PercolatorClient
import PercolatorProtocol
import XCTest

/// Settings > Panels (#1429): the host's pane lists its panels, a panel's page writes and removes its refresh override,
/// overrides of a panel that is gone are listed and removed; a project's page lists its own panels and approves one.
final class PanelSettingsUITests: PercolatorUITestCase {
    private func installPanel(_ name: String, in root: URL, capabilities: String = "[]") throws {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"{"panelAPI":1,"capabilities":\#(capabilities),"title":"Pull requests","run":["/bin/sh","-c","echo warming up >&2; echo '{}'"],"refresh":{"every":60}}"#
            .write(to: folder.appending(path: "panel.json"), atomically: true, encoding: .utf8)
    }

    private func hostSettings() async throws -> HostSettings? {
        try await daemon.withConnection { _, welcome in welcome.snapshot.hostSettings }
    }

    func testTheHostPaneWritesAndRemovesOverrides() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try installPanel("prs", in: daemon.home.appending(path: "panels", directoryHint: .isDirectory))
        try await daemon.withConnection { client, _ in
            _ = try await client.request(.hostSetSetting(HostSettingParams(key: HostSettingKey.panelEvery("gone"), value: .int(120))))
            // A run for the page's Last run and Show Output.
            _ = try await client.request(.panelCheck(PanelCheckParams(sessionID: seed.root.id, panel: "prs")))
        }
        launchApp()
        openSettings(tab: "Panels", pane: "panels-pane")

        let row = element("panel-settings-row-prs")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the host's panel isn't listed")
        let remove = element("panel-settings-remove-gone")
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "the override of a removed panel isn't listed")
        remove.click()
        _ = try await daemon.poll("panels.every.gone removed", timeout: .seconds(10)) {
            try await self.hostSettings()?.panelEvery?["gone"] == nil ? true : nil
        }

        row.click()
        XCTAssertTrue(element("panel-settings-detail").waitForExistence(timeout: 10), "the panel's page didn't open")
        let refresh = element("panel-settings-refresh")
        XCTAssertTrue(refresh.waitForExistence(timeout: 10))
        refresh.click()
        app.menuItems["Pause while hidden"].click()
        _ = try await daemon.poll("panels.refresh.prs paused", timeout: .seconds(10)) {
            try await self.hostSettings()?.panelRefresh?["prs"] == .paused ? true : nil
        }
        refresh.click()
        app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Default'")).firstMatch.click()
        _ = try await daemon.poll("panels.refresh.prs removed", timeout: .seconds(10)) {
            try await self.hostSettings()?.panelRefresh == nil ? true : nil
        }
        XCTAssertTrue(element("panel-settings-last-run").exists)
        let show = element("panel-settings-show-output")
        XCTAssertTrue(show.exists, "the check's run has no Show Output")
        show.click()
        let output = element("panel-settings-output")
        XCTAssertTrue(output.waitForExistence(timeout: 10), "Show Output didn't open")
        XCTAssertTrue("\(output.value ?? output.label)".contains("warming up") || output.label.contains("warming up"), "the output isn't the run's stderr")
        element("panel-settings-output-done").click()
        XCTAssertTrue(waitGone(output), "Done didn't close the output")
        XCTAssertTrue(element("panel-settings-reveal").exists, "This Mac's panel offers Reveal in Finder")
    }

    func testAProjectPagesPanelIsApprovedFromSettings() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try installPanel("local", in: seed.repo.appending(path: ".percolator/panels", directoryHint: .isDirectory), capabilities: #"["terminal.run"]"#)
        launchApp()
        openProjectSettings()

        let link = element("settings-panels-link")
        XCTAssertTrue(link.waitForExistence(timeout: 10), "no Panels row on the project page")
        link.click()
        let row = element("panel-settings-row-local")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the project's panel isn't listed")
        XCTAssertTrue("\(row.label)".contains("Needs approval"), "the row doesn't say it waits for approval: \(row.label)")
        row.click()
        let approve = element("panel-settings-approve")
        XCTAssertTrue(approve.waitForExistence(timeout: 10), "no approval on the panel's page")
        // #1478: the page says what the panel's buttons can do before it is approved.
        let capability = element("panel-capability-terminal.run")
        XCTAssertTrue(capability.exists, "the panel's capabilities aren't listed")
        let words = "\(capability.value ?? "") \(capability.label)"
        XCTAssertTrue(words.contains("Run commands in a terminal"), "the capability reads \(words)")
        approve.click()
        _ = try await daemon.poll("the panel approved", timeout: .seconds(10)) {
            try await self.daemon.withConnection { client, _ -> Bool? in
                guard case .panels(let panels) = try await client.request(.panelCatalog(PanelCatalogParams(projectID: seed.project.id))) else { return nil }
                return panels.first { $0.name == "local" }?.needsApproval == false ? true : nil
            }
        }
        XCTAssertTrue(waitGone(approve), "the approval stayed after approving")
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }
}
