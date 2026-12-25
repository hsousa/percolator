import PercolatorClient
import PercolatorProtocol
import XCTest

/// Settings > Panels (#1429): the host's pane lists its panels, a panel's page writes and removes its refresh override,
/// overrides of a panel that is gone are listed and removed; its silent props are set and reset (#1486), or picked from its program's choices (#1569); a project's page lists its own panels and approves one.
final class PanelSettingsUITests: PercolatorUITestCase {
    private func installPanel(_ name: String, in root: URL, capabilities: String = "[]", props: String = "{}") throws {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"{"panelAPI":1,"capabilities":\#(capabilities),"title":"Pull requests","run":["/bin/sh","-c","echo warming up >&2; echo '{}'"],"refresh":{"every":60},"props":\#(props)}"#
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
        XCTAssertFalse(element("panel-settings-level").exists, "the host's page has one file to write")
        element("panel-settings-refresh-reset").click()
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

    func testAPanelsSilentPropsAreSetAndReset() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let props = #"{"limit":10,"drafts":false,"prompt":{"default":"Work on {n}","kind":"textarea","label":"Prompt"}}"#
        try installPanel("prs", in: daemon.home.appending(path: "panels", directoryHint: .isDirectory), props: props)
        launchApp()
        openSettings(tab: "Panels", pane: "panels-pane")
        let row = element("panel-settings-row-prs")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the host's panel isn't listed")
        row.click()

        let limit = element("panel-settings-prop-limit")
        XCTAssertTrue(limit.waitForExistence(timeout: 10), "no field for the limit prop")
        limit.click()
        limit.typeKey("a", modifierFlags: .command)
        limit.typeText("25\r")
        try await waitForProps(["limit": .number(25)])
        element("panel-settings-prop-drafts").click()
        try await waitForProps(["limit": .number(25), "drafts": .bool(true)])

        // A textarea is sent on leaving it.
        let prompt = element("panel-settings-prop-prompt")
        prompt.click()
        prompt.typeKey("a", modifierFlags: .command)
        prompt.typeText("Fix {n}\rfirst")
        limit.click()
        try await waitForProps(["limit": .number(25), "drafts": .bool(true), "prompt": .string("Fix {n}\nfirst")])

        for name in ["limit", "drafts", "prompt"] {
            let reset = element("panel-settings-prop-\(name)-reset")
            XCTAssertTrue(reset.waitForExistence(timeout: 10), "no Reset for \(name)")
            // The last row ends at the window's edge, where a click resizes the window.
            if name == "prompt" { reset.scroll(byDeltaX: 0, deltaY: -200) }
            reset.click()
            XCTAssertTrue(waitGone(reset), "\(name) wasn't reset")
        }
        try await waitForProps(nil)
        XCTAssertEqual(limit.value as? String, "10", "the default isn't shown again")
    }

    /// #1569: a prop's choices come from the panel's program, reload when the prop they depend on changes, take a typed value,
    /// and a failed load leaves a field and Retry.
    func testAPropsChoicesComeFromThePanelsProgram() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let folder = daemon.home.appending(path: "panels/board", directoryHint: .isDirectory)
        let broken = folder.appending(path: "broken")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"""
        input=$(cat)
        case "$input" in *'"kind":"choices"'*) ;; *) echo '{}'; exit 0 ;; esac
        if [ -f "$PERCOLATOR_PANEL_DIR/broken" ]; then echo "no network" >&2; exit 1; fi
        case "$input" in
          *'"prop":"project"'*) echo '{"panelAPI":1,"options":[{"value":"a","title":"Alpha"},{"value":"b","title":"Beta"}]}' ;;
          *'"project":"b"'*) echo '{"panelAPI":1,"options":[{"value":"b1","title":"Beta roadmap"}]}' ;;
          *) echo '{"panelAPI":1,"options":[{"value":"a1","title":"Alpha roadmap"}]}' ;;
        esac
        """#.write(to: folder.appending(path: "board.sh"), atomically: true, encoding: .utf8)
        try #"""
        {"panelAPI":1,"capabilities":[],"title":"Board","run":["/bin/sh","-c","exec /bin/sh \"$PERCOLATOR_PANEL_DIR/board.sh\""],
         "props":{"project":{"default":"a","label":"Project","choices":true},"view":{"default":"a1","label":"View","choices":{"dependsOn":["project"]}}}}
        """#.write(to: folder.appending(path: "panel.json"), atomically: true, encoding: .utf8)
        func waitForBoard(_ props: [String: JSONValue]) async throws {
            _ = try await daemon.poll("panels.props.board = \(props)", timeout: .seconds(10)) {
                try await self.hostSettings()?.panelProps?["board"] == props ? true : nil
            }
        }
        launchApp()
        openSettings(tab: "Panels", pane: "panels-pane")
        let row = element("panel-settings-row-board")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the panel isn't listed")
        row.click()

        let project = app.popUpButtons["panel-settings-prop-project"].firstMatch
        let view = app.popUpButtons["panel-settings-prop-view"].firstMatch
        XCTAssertTrue(waitForText("Alpha", in: project), "the project's title isn't shown: \(text(of: project))")
        XCTAssertTrue(waitForText("Alpha roadmap", in: view), "the view's title isn't shown: \(text(of: view))")
        attach("choices")
        project.click()
        app.menuItems["Beta"].click()
        try await waitForBoard(["project": .string("b")])
        // The saved view isn't among the new project's: it stays, as it is.
        XCTAssertTrue(waitForText("a1", in: view), "the unlisted value isn't shown as it is: \(text(of: view))")
        view.click()
        app.menuItems["Beta roadmap"].click()
        try await waitForBoard(["project": .string("b"), "view": .string("b1")])

        view.click()
        app.menuItems["Other…"].click()
        let field = app.textFields["panel-settings-prop-view"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Other… shows no field")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("typed\r")
        try await waitForBoard(["project": .string("b"), "view": .string("typed")])
        element("panel-settings-prop-view-choices-show").click()
        XCTAssertTrue(waitForText("typed", in: view), "the typed value isn't in the menu: \(text(of: view))")

        try Data().write(to: broken)
        project.click()
        app.menuItems["Alpha"].click()
        let problem = element("panel-settings-prop-view-choices-problem")
        XCTAssertTrue(problem.waitForExistence(timeout: 10), "the failed load isn't shown")
        XCTAssertTrue(text(of: problem).contains("no network"), "the reason isn't shown: \(text(of: problem))")
        XCTAssertTrue(field.exists, "a failed load leaves no field")
        attach("choices failed")
        try FileManager.default.removeItem(at: broken)
        element("panel-settings-prop-view-choices-retry").click()
        XCTAssertTrue(view.waitForExistence(timeout: 10), "Retry didn't bring the choices back")
        XCTAssertTrue(waitGone(problem), "the failure stayed")
    }

    private func waitForText(_ text: String, in element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate { [weak self] _, _ in
            MainActor.assumeIsolated { element.exists && self?.text(of: element) == text }
        }, object: nil)
        return XCTWaiter().wait(for: [shown], timeout: timeout) == .completed
    }

    private func waitForProps(_ props: [String: JSONValue]?) async throws {
        _ = try await daemon.poll("panels.props.prs = \(String(describing: props))", timeout: .seconds(10)) {
            try await self.hostSettings()?.panelProps?["prs"] == props ? true : nil
        }
    }

    /// #1516: a host panel's prop set on a project's page is that project's only, and its reset shows the host's again.
    func testAProjectSetsItsOwnValueForAHostPanel() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try installPanel("prs", in: daemon.home.appending(path: "panels", directoryHint: .isDirectory), props: #"{"limit":10}"#)
        try await daemon.withConnection { client, _ in
            _ = try await client.request(.hostSetSetting(HostSettingParams(key: HostSettingKey.panelProp("prs", "limit"), value: .json(.number(20)))))
        }
        func waitForProject(_ props: [String: JSONValue]?) async throws {
            _ = try await daemon.poll("the project's prs props = \(String(describing: props))", timeout: .seconds(10)) {
                let snapshot = try await self.daemon.withConnection { _, welcome in welcome.snapshot }
                XCTAssertEqual(snapshot.hostSettings?.panelProps?["prs"], ["limit": .number(20)], "the host's value changed")
                return snapshot.projects.first { $0.id == seed.project.id }?.settings?.panels?["prs"]?.user?.props == props ? true : nil
            }
        }
        launchApp()
        openProjectSettings()
        let link = element("settings-panels-link")
        XCTAssertTrue(link.waitForExistence(timeout: 10), "no Panels row on the project page")
        link.click()
        let row = element("panel-settings-row-prs")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the host's panel isn't listed on the project's page")
        XCTAssertTrue("\(row.label)".contains("Uses This Mac's settings"), "the row reads \(row.label)")
        row.click()

        let limit = element("panel-settings-prop-limit")
        XCTAssertTrue(limit.waitForExistence(timeout: 10), "no field for the limit prop")
        XCTAssertEqual(limit.value as? String, "20", "the host's value isn't shown")
        XCTAssertFalse(element("panel-settings-last-run").exists, "the host's last run shows on a project's page")
        limit.click()
        limit.typeKey("a", modifierFlags: .command)
        limit.typeText("25\r")
        try await waitForProject(["limit": .number(25)])
        let file = try String(contentsOf: seed.repo.appending(path: ".percolator.local.json"), encoding: .utf8)
        XCTAssertTrue(file.contains("prs") && file.contains("25"), "the value isn't in the project's own file: \(file)")
        let reset = element("panel-settings-prop-limit-reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 10), "no reset for a value set here")
        reset.click()
        try await waitForProject(nil)
        XCTAssertTrue(waitGone(reset), "the reset stayed")
        XCTAssertEqual(limit.value as? String, "20", "the host's value isn't shown again")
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

    /// #1430: a bundled panel is customized, told that the bundled one changed, compared, kept, and reset. The older
    /// version is made by editing the origin the copy remembers.
    func testABundledPanelIsCustomizedComparedAndReset() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let copy = daemon.home.appending(path: "panels/my-issues", directoryHint: .isDirectory)
        let origin = daemon.home.appending(path: "panel-origins/my-issues/panel.json")
        launchApp()
        openSettings(tab: "Panels", pane: "panels-pane")
        let row = element("panel-settings-row-my-issues")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the bundled panel isn't listed")
        row.click()
        let customize = element("panel-settings-customize")
        XCTAssertTrue(customize.waitForExistence(timeout: 10), "a bundled panel's page has no Customize")
        let folder = element("panel-settings-folder")
        XCTAssertTrue(text(of: folder).contains("bundled-panels/my-issues"), "the page doesn't say where the bundled panel is")
        attach("bundled panel")
        customize.click()
        let reset = element("panel-settings-reset-bundled")
        XCTAssertTrue(reset.waitForExistence(timeout: 10), "the copy's page has no Reset to Bundled")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appending(path: "panel.json").path), "nothing was copied")
        XCTAssertFalse(element("panel-settings-compare").exists, "Compare shows with nothing to compare")
        XCTAssertTrue(text(of: folder).hasSuffix("/panels/my-issues"), "the page doesn't show the copy's folder")
        XCTAssertEqual(app.state, .runningForeground, "Customize left Settings")
        attach("customized")

        try String(contentsOf: origin, encoding: .utf8).replacingOccurrences(of: "My issues", with: "Old issues")
            .write(to: origin, atomically: true, encoding: .utf8)
        element("settings-back").click()
        // Once the list has reloaded: the row moves to the host's section.
        let told = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "panel-settings-row-my-issues", "Bundled version updated"))
            .firstMatch
        XCTAssertTrue(told.waitForExistence(timeout: 10), "the list doesn't say the bundled version changed")
        told.click()
        let outdated = element("panel-settings-outdated")
        XCTAssertTrue(outdated.waitForExistence(timeout: 10), "the page doesn't say the bundled version changed")
        attach("bundled version updated")
        element("panel-settings-compare").click()
        XCTAssertTrue(element("panel-compare-file-panel.json").waitForExistence(timeout: 10), "the changed file isn't listed")
        attach("compare")
        XCTAssertFalse(element("panel-compare-file-my-issues.js").exists, "an unchanged file is listed")
        element("panel-compare-keep").click()
        XCTAssertTrue(waitGone(outdated), "Keep Mine left the notice")

        reset.click()
        let confirm = app.buttons["Reset to Bundled"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Reset to Bundled didn't ask")
        confirm.click()
        XCTAssertTrue(customize.waitForExistence(timeout: 10), "the bundled panel isn't back")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "the copy is still there")
    }

    private func text(of element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
    }

    /// The whole screen: Settings is its own window, with the sheet over it.
    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }
}
