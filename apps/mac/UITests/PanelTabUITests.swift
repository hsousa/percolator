import PercolatorClient
import PercolatorProtocol
import XCTest

/// Panel tabs (#1419, ADR 0050): a host panel's list draws with its title and badge on the tab, a row shows its detail,
/// a row action runs (#1424: `open.url` opens a browser tab; a verb the manifest doesn't declare is refused with a
/// notice), a folder change redraws, a failed run keeps the tree under a banner, and a removed panel offers Remove.
/// Grid and board (#1421): tiles select, a card dragged or moved by menu sends the move to the program, whose tree
/// then decides where the card is; a card's detail (#1566) shows on a click and stays through a move. Where a detail shows (#1587): beside a wide list, floating
/// over a board, covering a narrow tab. Nested rows (#1436):
/// ←/→ collapse and expand. The settings sheet (#1568): each level writes its own file.
final class PanelTabUITests: PercolatorUITestCase {
    /// The fixture panel prints `tree.json` from its own folder: no executable of its own (a shell from the system).
    /// Each run first appends its stdin as one line to `events` in its cache (outside its folder: a write there reruns it).
    private func installPanel(tree: String) throws -> URL {
        let folder = daemon.home.appending(path: "panels/prs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.manifest(run: Self.loggingRun)
            .write(to: folder.appending(path: "panel.json"), atomically: true, encoding: .utf8)
        try tree.write(to: folder.appending(path: "tree.json"), atomically: true, encoding: .utf8)
        return folder
    }

    private static let loggingRun =
        #"["/bin/sh","-c","cat >> \"$PERCOLATOR_PANEL_CACHE/events\"; echo >> \"$PERCOLATOR_PANEL_CACHE/events\"; cat \"$PERCOLATOR_PANEL_DIR/tree.json\""]"#

    /// The callback events the panel's program got so far.
    private func callbacks() -> [[String: Any]] {
        let log = daemon.home.appending(path: "panel-cache/host/prs/events")
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            guard let input = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let event = input["event"] as? [String: Any], event["kind"] as? String == "callback" else { return nil }
            return event
        }
    }

    /// Waits for the program's `count`th callback (1-based) and returns it.
    private func callback(_ count: Int, _ what: String) async throws -> [String: Any] {
        try await daemon.poll(what, timeout: .seconds(10)) {
            let events = callbacks()
            return events.count >= count ? events[count - 1] : nil
        }
    }

    private static func manifest(run: String) -> String {
        #"{"panelAPI":1,"capabilities":["open.url"],"title":"Pull requests","symbol":"arrow.triangle.pull","run":\#(run)}"#
    }

    private static func tree(rows: String) -> String {
        #"""
        {"panelAPI":1,"badge":{"text":"3","role":"attention"},
         "toolbar":[{"kind":"search","id":"q","placeholder":"Filter"}],
         "body":{"kind":"list","selection":"single","sections":[{"id":"open","title":"Open","rows":[\#(rows)]}]}}
        """#
    }

    private static let firstRows = #"""
        {"id":"r1","title":"Fix the crash","subtitle":"#12","badges":[{"text":"bug","role":"error"}],
         "actions":[{"title":"Open","symbol":"arrow.up.right.square","action":{"verb":"open.url","url":"https://example.invalid"}}],
         "detail":{"kind":"detail","title":"Fix the crash","fields":[{"label":"Author","value":"sam"}],"text":"Steps to reproduce"}},
        {"id":"r2","title":"Add a setting",
         "actions":[{"title":"Run","action":{"verb":"terminal.run","command":"true"}}]}
        """#

    private func openPanel(in session: SessionID, region: LayoutRegion? = nil) async throws -> PanelTab {
        let (client, _) = try await daemon.connect()
        let answer = try await client.request(.panelOpen(PanelOpenParams(sessionID: session, panel: "prs", region: region)))
        await client.close()
        switch answer {
        case .panelTab(let tab): return tab
        case let other: throw HarnessError.timedOut("panel.open answered \(other)")
        }
    }

    private func text(_ text: String, in container: XCUIElement) -> XCUIElement {
        container.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    /// The source and filter menus (#1656): a view is picked under its project's heading and named whole when the menu closes; a
    /// filter counts on the button until Clear Filters.
    func testASourceMenuSwitchesAndTheFilterMenuCountsAndClears() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: #"""
        {"panelAPI":1,"toolbar":[{"kind":"picker","id":"source","title":"Show","value":"mine","prominent":true,"options":[
            {"value":"mine","title":"Assigned","section":"Issues"},{"value":"next","title":"Roadmap › Next","section":"Roadmap","shortTitle":"Next"}]},
           {"kind":"spacer"},
           {"kind":"menu","id":"filters","title":"Filter","symbol":"line.3.horizontal.decrease.circle","items":[
             {"kind":"toggle","id":"drafts","title":"Drafts Only","value":false,"default":false},
             {"kind":"picker","id":"sort","title":"Sort By","value":"new","options":[{"value":"new","title":"Newest"},{"value":"old","title":"Oldest"}]}]},
           {"kind":"search","id":"q","placeholder":"Filter"}],
         "body":{"kind":"list","selection":"single","sections":[{"id":"open","rows":[{"id":"r1","title":"Fix the crash"}]}]}}
        """#)
        launchApp()
        selectRoot(timeout: 20)
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        XCTAssertTrue(element("panel-row-r1").waitForExistence(timeout: 15), "the list never drew")

        let source = element("panel-toolbar-source"), filters = element("panel-toolbar-filters")
        XCTAssertTrue(source.waitForExistence(timeout: 5) && filters.exists, "the source or filter menu is missing")
        XCTAssertTrue(shows(source, "Assigned"), source.debugDescription)
        source.click()
        XCTAssertTrue(app.menuItems["Next"].waitForExistence(timeout: 5), "the view isn't listed by its own name")
        XCTAssertTrue(app.menuItems["Roadmap"].exists || app.menus.staticTexts["Roadmap"].exists, "no heading for the project")
        app.menuItems["Next"].click()
        XCTAssertTrue(shows(source, "Roadmap › Next"), source.debugDescription)

        filters.click()
        XCTAssertTrue(app.menuItems["Drafts Only"].waitForExistence(timeout: 5), "the filter menu didn't open")
        XCTAssertTrue(app.menuItems["Sort By"].exists)
        app.menuItems["Drafts Only"].click()
        XCTAssertTrue(shows(filters, "1 filter active"), filters.debugDescription)
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        filters.click()
        let clear = app.menuItems["Clear Filters"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5) && clear.isEnabled, "nothing clears the filter")
        clear.click()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (value CONTAINS %@)", "active"), object: filters)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, filters.debugDescription)
    }

    /// Whether `element`'s accessibility value comes to contain `text`.
    private func shows(_ element: XCUIElement, _ text: String) -> Bool {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        return XCTWaiter().wait(for: [shown], timeout: 5) == .completed
    }

    func testAHostPanelDrawsReactsRedrawsFailsAndGoes() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let home = seed.root.id
        let folder = try installPanel(tree: Self.tree(rows: Self.firstRows))
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        XCTAssertTrue(text("Pull requests", in: tabElement).waitForExistence(timeout: 15), "the tab didn't take the manifest's title")
        XCTAssertTrue(text("3", in: tabElement).exists, "the tab didn't show the tree's badge")
        // Opened by another client: tab selection is per client, so the app keeps its own tab until clicked.
        tabElement.click()

        // The list and the toolbar draw; selecting a row shows its detail.
        let first = element("panel-row-r1")
        XCTAssertTrue(first.waitForExistence(timeout: 15), "the list never drew")
        XCTAssertTrue(element("panel-row-r2").exists)
        XCTAssertTrue(element("panel-toolbar-q").exists, "the toolbar's search field is missing")
        first.click()
        let detail = element("panel-detail")
        XCTAssertTrue(detail.waitForExistence(timeout: 10), "selecting the row didn't show its detail")
        XCTAssertTrue(text("Steps to reproduce", in: detail).exists)
        // The tab is too narrow for both: the detail covers the list until it closes.
        let close = element("panel-detail-close")
        close.click()
        XCTAssertTrue(waitGone(close), "Close didn't close the detail")
        first.rightClick()
        XCTAssertTrue(app.menuItems["Open"].waitForExistence(timeout: 5), "the row's context menu lost its action")
        app.typeKey(.escape, modifierFlags: [])

        // Double-click runs the row's first action: `open.url` opens a browser tab in the panel's session.
        first.doubleClick()
        let opened = try await daemon.poll("the action opened a browser tab", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == home }?.browserTabs?.first
        }
        XCTAssertTrue(opened.url.hasPrefix("https://example.invalid"), "the tab opened \(opened.url)")
        XCTAssertFalse(element("panel-notice").exists, "an action that ran showed a notice")
        // The browser tab may have taken the panel's place: show the panel again.
        tabElement.click()

        // The double-click selected the row too.
        XCTAssertTrue(close.waitForExistence(timeout: 10), "the selected row's detail is gone")
        close.click()

        // A verb the manifest doesn't declare (`terminal.run`) is refused: the notice says why; Dismiss hides it.
        let second = element("panel-row-r2")
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        second.doubleClick()
        let notice = element("panel-notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "the refused action said nothing")
        XCTAssertTrue(text("terminal.run", in: notice).exists, "the notice doesn't name the undeclared verb")
        notice.buttons["Dismiss"].click()
        XCTAssertTrue(waitGone(notice), "Dismiss didn't hide the notice")

        // Editing the panel's folder reruns it.
        try Self.tree(rows: Self.firstRows + #",{"id":"r3","title":"Third"}"#)
            .write(to: folder.appending(path: "tree.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(element("panel-row-r3").waitForExistence(timeout: 15), "the folder change didn't redraw")

        // A failing run keeps the tree under a banner.
        try Self.manifest(run: #"["/bin/sh","-c","echo broken >&2; exit 3"]"#)
            .write(to: folder.appending(path: "panel.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(element("panel-run-error").waitForExistence(timeout: 15), "no banner for the failed run")
        XCTAssertTrue(element("panel-row-r3").exists, "the failed run lost the last tree")

        // Gone: a placeholder with Remove, which closes the tab.
        try FileManager.default.removeItem(at: folder)
        let remove = element("panel-remove")
        XCTAssertTrue(remove.waitForExistence(timeout: 15), "a removed panel offers no Remove")
        remove.click()
        XCTAssertTrue(waitGone(tabElement), "Remove didn't close the tab")
        _ = try await daemon.poll("the panel tab left the session", timeout: .seconds(10)) {
            try await daemon.sessions().first { $0.id == home }?.panelTabs?.isEmpty ?? true ? true : nil
        }
    }

    /// #1488: with several rows selected the context menu has a submenu per row, whose action runs for that row only.
    func testAMultiSelectionsContextMenuReachesEachRowsActions() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: #"""
            {"panelAPI":1,"body":{"kind":"list","selection":"multi","sections":[{"id":"s","rows":[
              {"id":"a","title":"First row","actions":[{"title":"Archive","action":{"verb":"callback","id":"archive"}}]},
              {"id":"b","title":"Second row","actions":[{"title":"Archive","action":{"verb":"callback","id":"archive"}}]}]}]}}
            """#)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        let first = element("panel-row-a")
        XCTAssertTrue(first.waitForExistence(timeout: 15), "the list never drew")
        first.click()
        XCUIElement.perform(withKeyModifiers: .command) { element("panel-row-b").click() }
        first.rightClick()
        XCTAssertTrue(app.menuItems["First row"].waitForExistence(timeout: 5), "no submenu for the first row")
        let second = app.menuItems["Second row"]
        XCTAssertTrue(second.exists, "no submenu for the second row")
        second.hover()
        let archive = second.menuItems["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5), "the row's submenu lacks its action")
        archive.click()
        let event = try await callback(1, "the submenu's action reached the program")
        XCTAssertEqual(event["rows"] as? [String], ["b"])
    }

    /// #1659: a detail's Markdown draws, its raw HTML as text, and a click on its link opens a browser tab of the session.
    func testAMarkdownDetailDrawsAndItsLinkOpensABrowserTab() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let home = seed.root.id
        _ = try installPanel(tree: #"""
            {"panelAPI":1,"body":{"kind":"detail","title":"Issue","markdown":true,
              "text":"## Steps\n\n- [x] Reproduced\n\n[Report](https://example.invalid/report)\n\n<b>raw</b>\n\n```swift\nlet cut = 1"}}
            """#)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: home)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        let detail = element("panel-detail")
        XCTAssertTrue(detail.waitForExistence(timeout: 15), "the detail never drew")
        XCTAssertTrue(text("Reproduced", in: detail).waitForExistence(timeout: 10), "the Markdown never drew")
        XCTAssertFalse(text("## Steps", in: detail).exists, "the heading shows its source")
        XCTAssertTrue(text("<b>raw</b>", in: detail).exists, "raw HTML isn't text")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        // A `Text` link run is a link element reported not hittable (`PreviewTabUITests`): click its centre.
        let link = detail.links["Report"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), "the link isn't a link")
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let opened = try await daemon.poll("the link opened a browser tab", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == home }?.browserTabs?.first
        }
        XCTAssertEqual(opened.url, "https://example.invalid/report")
    }

    /// #1663: a remote image asks before it loads; Always Load is kept with the panel and the settings sheet takes it back. The
    /// host answers nobody, so an allowed image ends at Try Again.
    func testARemoteImageAsksOnceAndTheSettingsTakeItsHostBack() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: #"""
            {"panelAPI":1,"body":{"kind":"detail","title":"Issue","markdown":true,
              "text":"Before\n\n![The board](https://images.invalid/board.png)\n\n<img width=\"200\" height=\"100\" src=\"http://plain.invalid/a.png\">",
              "actions":[{"title":"Configure","style":"primary","action":{"verb":"settings.open"}}]}}
            """#)
        launchApp()
        selectRoot(timeout: 20)
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        let allow = element("panel-image-allow-images.invalid")
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "the image doesn't ask")
        XCTAssertTrue(element("panel-image-place-http://plain.invalid/a.png").exists, "the http image has no box")
        XCTAssertFalse(element("panel-image-allow-plain.invalid").exists, "an http image can be allowed")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        allow.click()
        XCTAssertTrue(element("panel-image-retry-https://images.invalid/board.png").waitForExistence(timeout: 30), "the allowed image was never tried")
        XCTAssertFalse(allow.exists, "it still asks")

        element("panel-action-detail-0").click()
        let remove = element("panel-settings-image-host-remove-images.invalid")
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "the settings don't list the host")
        remove.click()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 10), "the host stayed")
        element("panel-settings-sheet-done").click()
        XCTAssertTrue(allow.waitForExistence(timeout: 10), "a host taken back doesn't ask again")
    }

    /// #1661: a detail's sections draw their heading, note and entries, each with its title, badge and text.
    func testADetailsSectionsDrawTheirEntries() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: #"""
            {"panelAPI":1,"body":{"kind":"detail","title":"Issue","text":"The body.","sections":[
              {"id":"comments","title":"Comments","note":"2 earlier comments aren't shown.","entries":[
                {"id":"c1","title":"kim","date":"2026-12-05T12:00:00Z","text":"**Same** here","markdown":true},
                {"id":"c2","title":"sam","badges":[{"text":"Shortened"}],"text":"Fixed."}]}]}}
            """#)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        let section = element("panel-detail-section-comments")
        XCTAssertTrue(section.waitForExistence(timeout: 15), "the section never drew")
        XCTAssertTrue(text("2 earlier comments aren't shown.", in: section).exists, "no note")
        let first = element("panel-detail-entry-c1")
        XCTAssertTrue(text("Same here", in: first).waitForExistence(timeout: 10), "the entry's Markdown never drew")
        XCTAssertTrue(text("kim", in: first).exists, "the entry has no title")
        XCTAssertTrue(text("Shortened", in: element("panel-detail-entry-c2")).exists, "the entry has no badge")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// A toolbar picker draws its value only (#1493); its title is still what VoiceOver reads.
    func testAToolbarPickerKeepsItsTitleAsTheAccessibilityLabel() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: #"""
            {"panelAPI":1,"toolbar":[{"kind":"picker","id":"label","title":"Label","value":"all",
               "options":[{"value":"all","title":"All labels"},{"value":"bug","title":"Bug"}]}],
             "body":{"kind":"empty","title":"Nothing"}}
            """#)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        let picker = element("panel-toolbar-label")
        XCTAssertTrue(picker.waitForExistence(timeout: 15), "the toolbar's picker is missing")
        XCTAssertEqual(picker.label, "Label")
        XCTAssertEqual(picker.value as? String, "All labels")
    }

    /// A run the person caused spins the tab (#1539; said in its value), selected or not, and moves nothing in the
    /// toolbar: a toolbar change, then the tab menu's Refresh on a tab behind another. A background rerun stays silent.
    func testATabSaysItIsUpdatingWhileThePersonsRunGoes() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let folder = try installPanel(tree: #"""
            {"panelAPI":1,"toolbar":[{"kind":"toggle","id":"mine","title":"Mine"},
               {"kind":"button","id":"new","title":"New","style":"primary","action":{"verb":"callback","id":"new"}}],
             "body":{"kind":"list","sections":[{"id":"s","rows":[{"id":"r1","title":"First"}]}]}}
            """#)
        // Runs wait while this file exists (outside the panel's folder: a change there reruns it).
        let hold = daemon.home.appending(path: "hold-panel")
        try Self.manifest(run: #"["/bin/sh","-c","while [ -e '\#(hold.path)' ]; do sleep 0.1; done; cat \"$PERCOLATOR_PANEL_DIR/tree.json\""]"#)
            .write(to: folder.appending(path: "panel.json"), atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        let other = element("tab-\(seed.root.effectiveLayout.surfaces(in: .main)[0].id)")
        tabElement.click()
        XCTAssertTrue(element("panel-row-r1").waitForExistence(timeout: 15), "the list never drew")
        let updating = NSPredicate(format: "value CONTAINS %@", "Updating")
        let settled = NSCompoundPredicate(notPredicateWithSubpredicate: updating)
        await fulfillment(of: [expectation(for: settled, evaluatedWith: tabElement)], timeout: 5)

        let new = element("panel-toolbar-new")
        let (tabFrame, newFrame) = (tabElement.frame, new.frame)
        try Data().write(to: hold)
        element("panel-toolbar-mine").click()
        await fulfillment(of: [expectation(for: updating, evaluatedWith: tabElement)], timeout: 5)
        XCTAssertEqual(tabElement.frame, tabFrame, "the spinner moved the tab")
        XCTAssertEqual(new.frame, newFrame, "the run moved the toolbar")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        // Behind another tab it still spins, and stops with the run.
        other.click()
        XCTAssertTrue(updating.evaluate(with: tabElement), "the spinner left with the selection")
        try FileManager.default.removeItem(at: hold)
        await fulfillment(of: [expectation(for: settled, evaluatedWith: tabElement)], timeout: 10)

        try Data().write(to: hold)
        tabElement.rightClick()
        let refresh = app.menuItems["Refresh"].firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 5), "the tab's menu has no Refresh")
        refresh.click()
        await fulfillment(of: [expectation(for: updating, evaluatedWith: tabElement)], timeout: 5)
        try FileManager.default.removeItem(at: hold)
        await fulfillment(of: [expectation(for: settled, evaluatedWith: tabElement)], timeout: 10)
    }

    /// #1568: Configure on an empty panel opens its settings sheet; each level writes its own file only, the open tab reruns
    /// with the value in force, and Reset removes the key and shows the inherited value. The tab's menu opens the same sheet.
    func testConfigureOpensTheSettingsSheetThatWritesEachLevel() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let folder = try installPanel(
            tree: #"{"panelAPI":1,"body":{"kind":"empty","title":"Not set up","action":{"title":"Configure","action":{"verb":"settings.open"}}}}"#)
        try #"{"panelAPI":1,"capabilities":[],"title":"Pull requests","run":\#(Self.loggingRun),"props":{"limit":10}}"#
            .write(to: folder.appending(path: "panel.json"), atomically: true, encoding: .utf8)
        let mine = seed.repo.appending(path: ".percolator.local.json")
        let shared = seed.repo.appending(path: ".percolator.json")
        func limit(in file: URL) -> Double? {
            guard let data = try? Data(contentsOf: file), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let panel = (root["panels"] as? [String: Any])?["prs"] as? [String: Any] else { return nil }
            return ((panel["props"] as? [String: Any])?["limit"] as? NSNumber)?.doubleValue
        }
        func waitForFiles(mine wantMine: Double?, shared wantShared: Double?) async throws {
            _ = try await daemon.poll("limit \(String(describing: wantMine)) for me, \(String(describing: wantShared)) shared", timeout: .seconds(10)) {
                limit(in: mine) == wantMine && limit(in: shared) == wantShared ? true : nil
            }
        }
        func waitForRun(limit: Double) async throws {
            let log = daemon.home.appending(path: "panel-cache/host/prs/events")
            _ = try await daemon.poll("a run with limit \(limit)", timeout: .seconds(10)) {
                let last = try? String(contentsOf: log, encoding: .utf8).split(separator: "\n").last
                let input = try? JSONSerialization.jsonObject(with: Data((last ?? "").utf8)) as? [String: Any]
                return ((input?["props"] as? [String: Any])?["limit"] as? NSNumber)?.doubleValue == limit ? true : nil
            }
        }
        launchApp()
        selectRoot(timeout: 20)
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        let configure = element("panel-action-empty-0")
        XCTAssertTrue(configure.waitForExistence(timeout: 15), "the empty panel has no Configure")
        configure.click()
        let done = element("panel-settings-sheet-done")
        XCTAssertTrue(done.waitForExistence(timeout: 10), "Configure didn't open the settings")
        let field = element("panel-settings-prop-limit")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no field for the limit prop")
        let source = element("panel-settings-prop-limit-source")
        XCTAssertEqual((source.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? source.label, "Panel default")
        XCTAssertFalse(element("panel-settings-prop-limit-reset").exists, "Reset shows with nothing set")
        func type(_ value: String) {
            field.click()
            field.typeKey("a", modifierFlags: .command)
            field.typeText(value)
        }

        let level = element("panel-settings-level")
        XCTAssertTrue(level.exists, "no choice of where to save")
        level.radioButtons["Shared"].click()
        // Text left in the field goes to the level it was typed at.
        type("50")
        level.radioButtons["Only Me"].click()
        try await waitForFiles(mine: nil, shared: 50)
        try await waitForRun(limit: 50)
        XCTAssertEqual(field.value as? String, "50", "the shared value isn't shown as the one inherited")
        type("25\r")
        try await waitForFiles(mine: 25, shared: 50)
        try await waitForRun(limit: 25)
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "panel settings sheet"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(done.exists, "Return in a field closed the sheet")

        let reset = element("panel-settings-prop-limit-reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 10), "no Reset for a value set here")
        reset.click()
        try await waitForFiles(mine: nil, shared: 50)
        try await waitForRun(limit: 50)
        XCTAssertTrue(waitGone(reset), "the Reset stayed")
        XCTAssertEqual(field.value as? String, "50", "the inherited value isn't shown")
        // Done keeps the sheet for text that can't be saved, and saves what can.
        type("abc")
        done.click()
        XCTAssertTrue(element("panel-settings-prop-limit-problem").waitForExistence(timeout: 5), "nothing says why the text wasn't saved")
        XCTAssertTrue(done.exists, "Done dropped the text")
        type("30")
        done.click()
        XCTAssertTrue(waitGone(done), "Done didn't close the sheet")
        try await waitForFiles(mine: 30, shared: 50)

        tabElement.rightClick()
        let item = app.menuItems["Settings…"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the tab's menu has no Settings…")
        // The app menu has its own Settings…: the tab menu's is the one on screen.
        app.menuItems.matching(NSPredicate(format: "title == 'Settings…'")).allElementsBoundByIndex.first { $0.isHittable }?.click()
        XCTAssertTrue(done.waitForExistence(timeout: 10), "the tab's menu didn't open the settings")
    }

    /// A body form and a toolbar button that opens a form in a sheet (#1420).
    private static let formTree = #"""
        {"panelAPI":1,
         "toolbar":[{"kind":"button","id":"new","title":"New Branch","symbol":"plus",
           "form":{"id":"sheet","title":"New branch","fields":[{"kind":"text","id":"branch","label":"Branch","required":true}],
                   "submit":{"title":"Create","action":{"verb":"callback","id":"branch"}}}}],
         "body":{"kind":"form","id":"f","title":"New worktree","fields":[
           {"kind":"text","id":"name","label":"Name","required":true,"placeholder":"feature/name"},
           {"kind":"toggle","id":"start","label":"Start the agent","value":true},
           {"kind":"date","id":"due","label":"Due"}],
          "submit":{"title":"Create","action":{"verb":"callback","id":"create"}},"cancel":{"title":"Clear"}}}
        """#

    func testAFormWaitsForItsRequiredFieldSubmitsAndAButtonOpensOneInASheet() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: Self.formTree)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()

        // The form draws with its fields; submit waits for the required name.
        XCTAssertTrue(element("panel-form-f").waitForExistence(timeout: 15), "the form never drew")
        let name = element("panel-field-name")
        XCTAssertTrue(name.exists && element("panel-field-start").exists && element("panel-field-due").exists)
        let submit = element("panel-submit")
        XCTAssertFalse(submit.isEnabled, "submit is live with a required field empty")
        name.click()
        name.typeText("feature/forms")
        XCTAssertTrue(submit.isEnabled, "submit stayed disabled with every required field set")

        // Submit runs the form's callback with its values.
        submit.click()
        let submitted = try await callback(1, "the submit reached the program")
        XCTAssertEqual(submitted["id"] as? String, "create")
        XCTAssertEqual(submitted["form"] as? String, "f")
        XCTAssertEqual((submitted["values"] as? [String: Any])?["name"] as? String, "feature/forms")
        XCTAssertFalse(element("panel-notice").exists, "a submit that ran showed a notice")

        // Clear restores the tree's values.
        element("panel-cancel").click()
        XCTAssertNotEqual(name.value as? String, "feature/forms", "Clear kept the typed value")

        // The toolbar button opens its form in a sheet; Cancel closes it without running anything.
        element("panel-toolbar-new").click()
        let sheet = element("panel-form-sheet")
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "the button's form didn't open in a sheet")
        XCTAssertTrue(element("panel-field-branch").exists)
        sheet.descendants(matching: .any).matching(identifier: "panel-cancel").firstMatch.click()
        XCTAssertTrue(waitGone(sheet), "Cancel didn't close the sheet")
    }

    /// Nested rows (#1436): a run starting collapsed over a job.
    private static let outlineRows = #"""
        {"id":"run","title":"Run 88","collapsed":true,"children":[{"id":"job","title":"Build"}]},
        {"id":"other","title":"Run 87"}
        """#

    func testANestedRowExpandsWithRightArrowAndCollapsesWithLeft() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: Self.tree(rows: Self.outlineRows))
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()

        // The run starts collapsed: its job isn't drawn.
        let run = element("panel-row-run")
        XCTAssertTrue(run.waitForExistence(timeout: 15), "the list never drew")
        XCTAssertFalse(element("panel-row-job").exists, "a collapsed row drew its child")
        XCTAssertTrue((run.value as? String)?.contains("Collapsed") ?? false, "the row doesn't say it's collapsed")

        // → expands the selected run, ← collapses it again.
        run.click()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(element("panel-row-job").waitForExistence(timeout: 5), "→ didn't show the child row")
        XCTAssertTrue((run.value as? String)?.contains("Expanded") ?? false, "the row doesn't say it's expanded")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(waitGone(element("panel-row-job"), timeout: 5), "← didn't hide the child row")
    }

    /// A grid (#1421): tiles draw and a click selects one.
    private static let gridTree = #"""
        {"panelAPI":1,"body":{"kind":"grid","tiles":[
          {"id":"t1","title":"Release notes","icon":{"symbol":"doc.text","tint":"#1E88E5"},"badges":[{"text":"new","role":"info"}]},
          {"id":"t2","title":"Changelog"}]}}
        """#

    /// A board (#1421): to do (c1, c2), doing (d1), a locked done, an empty later.
    private static let boardTree = #"""
        {"panelAPI":1,"body":{"kind":"board","move":"move","columns":[
          {"id":"todo","title":"To do","tint":"#8E24AA","cards":[{"id":"c1","title":"Write the spec"},{"id":"c2","title":"Review"}]},
          {"id":"doing","title":"Doing","limit":1,"cards":[{"id":"d1","title":"Ship it"}]},
          {"id":"done","title":"Done","droppable":false,"cards":[]},
          {"id":"later","title":"Later","emptyText":"Nothing yet","cards":[]}]}}
        """#

    func testAGridSelectsATileAndABoardCardMoveRunsTheProgram() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let folder = try installPanel(tree: Self.gridTree)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()

        // The grid draws its tiles; a click selects one.
        let tile = element("panel-tile-t1")
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "the grid never drew")
        XCTAssertTrue(element("panel-tile-t2").exists)
        tile.click()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Selected"), object: tile)
        XCTAssertEqual(XCTWaiter().wait(for: [selected], timeout: 5), .completed, "a click didn't select the tile")
        // The click gave the grid keyboard focus: → selects the next tile.
        app.typeKey(.rightArrow, modifierFlags: [])
        let next = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Selected"), object: element("panel-tile-t2"))
        XCTAssertEqual(XCTWaiter().wait(for: [next], timeout: 5), .completed, "→ didn't move the selection after a click")

        // The board draws its columns and cards.
        try Self.boardTree.write(to: folder.appending(path: "tree.json"), atomically: true, encoding: .utf8)
        let card = element("panel-card-c1")
        XCTAssertTrue(card.waitForExistence(timeout: 15), "the board never drew")
        let todo = element("panel-column-todo")
        XCTAssertTrue(todo.exists && element("panel-column-doing").exists && element("panel-column-later").exists)
        XCTAssertTrue(text("Nothing yet", in: element("panel-column-later")).exists, "the empty column's text is missing")

        // A drag onto another column sends the move to the program; its tree (unchanged) keeps the card in To do.
        card.click(forDuration: 0.5, thenDragTo: element("panel-card-d1"), withVelocity: .slow, thenHoldForDuration: 0.6)
        let dragged = try await callback(1, "the drag reached the program")
        XCTAssertEqual(dragged["id"] as? String, "move")
        XCTAssertEqual((dragged["move"] as? [String: Any])?["card"] as? String, "c1")
        XCTAssertEqual((dragged["move"] as? [String: Any])?["to"] as? String, "doing")
        let backHome = todo.descendants(matching: .any).matching(identifier: "panel-card-c1").firstMatch
        XCTAssertTrue(backHome.waitForExistence(timeout: 10), "the program's tree didn't keep the card in To do")

        // "Move to…" offers the droppable columns but the card's own and the locked one.
        backHome.rightClick()
        let moveTo = app.menuItems["Move to…"]
        XCTAssertTrue(moveTo.waitForExistence(timeout: 5), "the card's menu has no Move to…")
        moveTo.hover()
        XCTAssertTrue(app.menuItems["Later"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.menuItems["Doing"].exists)
        XCTAssertFalse(app.menuItems["Done"].exists, "Move to… offered the locked column")
        XCTAssertFalse(app.menuItems["To do"].exists, "Move to… offered the card's own column")
        app.menuItems["Later"].click()
        let moved = try await callback(2, "the menu move reached the program")
        XCTAssertEqual((moved["move"] as? [String: Any])?["to"] as? String, "later")
        XCTAssertTrue(todo.descendants(matching: .any).matching(identifier: "panel-card-c1").firstMatch.waitForExistence(timeout: 10),
                      "the program's tree didn't keep the card in To do")
    }

    /// The reorder container stands around the scroll view (#1673): a card of a scrolled board drops where the pointer is.
    func testAScrolledBoardsCardDropsWhereThePointerIs() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let columns = ["a", "b"].map { column in
            let cards = (0 ..< 60).map { #"{"id":"\#(column)\#($0)","title":"Card \#(column)\#($0)"}"# }
            return #"{"id":"\#(column)","title":"\#(column)","cards":[\#(cards.joined(separator: ","))]}"#
        }
        _ = try installPanel(tree: #"{"panelAPI":1,"body":{"kind":"board","move":"move","columns":[\#(columns.joined(separator: ","))]}}"#)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        XCTAssertTrue(element("panel-card-a0").waitForExistence(timeout: 15), "the board never drew")
        let card = element("panel-card-a30"), target = element("panel-card-b32")
        let board = app.scrollViews.containing(.any, identifier: "panel-column-a").firstMatch
        for _ in 0 ..< 40 where !(card.exists && target.exists && card.isHittable && target.isHittable) {
            board.scroll(byDeltaX: 0, deltaY: -120)
        }
        XCTAssertTrue(card.isHittable && target.isHittable, "the board didn't scroll to the cards")
        card.click(forDuration: 0.5, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.6)
        let move = try await callback(1, "the drag reached the program")["move"] as? [String: Any]
        XCTAssertEqual(move?["card"] as? String, "a30")
        XCTAssertEqual(move?["to"] as? String, "b")
        XCTAssertTrue((32 ... 33).contains(move?["index"] as? Int ?? -1), "dropped at \(String(describing: move?["index"]))")
    }

    /// #1566: a click on a card shows its detail, Space hides and shows it, and moving the card keeps both.
    func testACardShowsItsDetailAndKeepsItThroughAMove() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: #"""
            {"panelAPI":1,"body":{"kind":"board","move":"move","columns":[
              {"id":"todo","title":"To do","cards":[
                {"id":"c1","title":"Write the spec","detail":{"kind":"detail","fields":[{"label":"Author","value":"sam"}],"text":"Steps"}},
                {"id":"c2","title":"Review"}]},
              {"id":"doing","title":"Doing","cards":[]}]}}
            """#)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()

        let card = element("panel-card-c1")
        XCTAssertTrue(card.waitForExistence(timeout: 15), "the board never drew")
        card.click()
        let field = element("panel-detail-field-0")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "a click didn't show the card's detail: \(app.debugDescription)")
        XCTAssertTrue(card.isHittable, "the detail covers its card")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(waitGone(field), "Space didn't hide the detail")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Space didn't show the detail again")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(waitGone(field), "Space didn't hide the detail again")
        card.click()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "a click on the selected card didn't show its hidden detail")

        app.typeKey(.rightArrow, modifierFlags: [.option, .command])
        let moved = try await callback(1, "the move reached the program")
        XCTAssertEqual((moved["move"] as? [String: Any])?["to"] as? String, "doing")
        XCTAssertTrue(field.exists, "the move closed the detail")
        XCTAssertEqual(element("panel-card-c1").value as? String, "Selected", "the move dropped the selection")

        element("panel-card-c2").click()
        XCTAssertTrue(waitGone(field), "a card without a detail kept the last one's")
    }

    /// #1660: a long detail's actions are in reach without scrolling, Close and Esc close it, and a form's typed values
    /// go only once the person says so.
    func testADetailClosesAndKeepsItsActionsInReach() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let text = Array(repeating: "A line of a long issue.", count: 300).joined(separator: "\\n")
        _ = try installPanel(tree: #"""
            {"panelAPI":1,"body":{"kind":"list","selection":"single","sections":[{"id":"s","rows":[
              {"id":"long","title":"Long issue","detail":{"kind":"detail","title":"Long issue","text":"\#(text)",
                "actions":[{"title":"Archive","action":{"verb":"callback","id":"archive"}},
                           {"title":"Lock","symbol":"lock","disabled":true,"action":{"verb":"callback","id":"lock"}}]}},
              {"id":"reply","title":"Reply","detail":{"kind":"form","id":"f","fields":[{"kind":"text","id":"t","label":"Text"}],
                "submit":{"title":"Send","action":{"verb":"callback","id":"send"}}}}]}]}}
            """#)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()

        let long = element("panel-row-long")
        XCTAssertTrue(long.waitForExistence(timeout: 15), "the list never drew")
        long.click()
        let action = element("panel-action-detail-0"), close = element("panel-detail-close")
        XCTAssertTrue(action.waitForExistence(timeout: 5), "the detail never showed: \(app.debugDescription)")
        XCTAssertTrue(action.isHittable, "the detail's action needs scrolling")
        // The control under the pointer lights up, unless it is disabled.
        let lock = element("panel-action-detail-1")
        XCTAssertTrue(lock.waitForExistence(timeout: 5), "the disabled action isn't in the bar")
        tabElement.hover()
        let shades = try (shade(of: close), shade(of: lock))
        lock.hover()
        XCTAssertEqual(try shade(of: lock), shades.1, accuracy: 0.015, "a disabled control lit up")
        close.hover()
        XCTAssertGreaterThan(abs(try shade(of: close) - shades.0), 0.015, "Close didn't light up")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "panel-detail-glass"
        shot.lifetime = .keepAlways
        add(shot)
        close.click()
        XCTAssertTrue(waitGone(close), "Close didn't close the detail")
        long.click()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "the row didn't open again after Close")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(close), "Esc didn't close the detail")

        element("panel-row-reply").click()
        let field = element("panel-field-t")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the form never showed")
        field.click()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(field), "Esc in an untouched form didn't close it")
        element("panel-row-reply").click()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the form didn't open again")
        field.click()
        field.typeText("typed")
        app.typeKey(.escape, modifierFlags: [])
        let keep = app.buttons["Keep Editing"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5), "Esc didn't ask about the typed values")
        keep.click()
        XCTAssertTrue(waitGone(keep))
        XCTAssertEqual(field.value as? String, "typed", "Esc lost the typed value")
        close.click()
        let discard = app.buttons["Discard"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "Close didn't ask about the typed values")
        discard.click()
        XCTAssertTrue(waitGone(field), "Discard didn't close the form")
    }

    /// The mean brightness (0-1) of what `element` draws, half a second after the pointer moved.
    private func shade(of element: XCUIElement) throws -> Double {
        Thread.sleep(forTimeInterval: 0.5)
        let shot = element.screenshot().image
        let image = try XCTUnwrap(shot.cgImage(forProposedRect: nil, context: nil, hints: nil))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        XCTAssertTrue(drawn)
        return pixels.reduce(0) { $0 + Double($1) } / Double(pixels.count) / 255
    }

    private func keepScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private static let detailActions = #"""
        [{"title":"Start Session","symbol":"plus.bubble","style":"primary","action":{"verb":"callback","id":"start"}},
         {"title":"Open","symbol":"safari","action":{"verb":"callback","id":"open"}},
         {"title":"Copy","symbol":"doc.on.doc","action":{"verb":"callback","id":"copy"}},
         {"title":"Archive","style":"destructive","action":{"verb":"callback","id":"archive"}}]
        """#

    /// #1587: over a wide board a card's detail floats at the trailing side with its own card in sight, expands to cover the
    /// board, folds actions into its menu, and closes on a click on the board's empty space.
    func testABoardsDetailFloatsExpandsAndClosesOutside() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let text = Array(repeating: "A line of a long issue.", count: 80).joined(separator: "\\n")
        let columns = (0 ..< 4).map { column in
            #"{"id":"k\#(column)","title":"Column \#(column)","cards":[{"id":"c\#(column)","title":"Card \#(column)","detail":{"kind":"detail","title":"Card \#(column)","fields":[{"label":"Author","value":"sam"}],"text":"\#(text)","actions":\#(Self.detailActions)}}]}"#
        }
        _ = try installPanel(tree: #"{"panelAPI":1,"body":{"kind":"board","columns":[\#(columns.joined(separator: ","))]}}"#)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id, region: .main)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()

        let card = element("panel-card-c1")
        XCTAssertTrue(card.waitForExistence(timeout: 15), "the board never drew")
        card.click()
        let detail = element("panel-detail"), expand = element("panel-detail-expand")
        XCTAssertTrue(detail.waitForExistence(timeout: 5), "a click didn't show the detail")
        XCTAssertTrue(expand.waitForExistence(timeout: 5), "a wide board's detail can't expand: \(app.debugDescription)")
        keepScreenshot("board-trailing")
        XCTAssertLessThanOrEqual(card.frame.maxX, detail.frame.minX, "the detail covers its card")
        let trailing = detail.frame.width
        expand.click()
        let wider = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in detail.frame.width > trailing + 100 }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [wider], timeout: 5), .completed, "Expand didn't widen the detail")
        keepScreenshot("board-expanded")
        expand.click()
        let narrower = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in abs(detail.frame.width - trailing) < 2 }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [narrower], timeout: 5), .completed, "Shrink didn't bring the board back")

        element("panel-detail-more").click()
        let archive = app.menuItems["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5), "the menu lacks the folded action")
        archive.click()
        let folded = try await callback(1, "the folded action reached the program")
        XCTAssertEqual(folded["id"] as? String, "archive")
        XCTAssertEqual(folded["rows"] as? [String], ["c1"])

        // On the detail itself, between its controls: stays.
        detail.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.7)).click()
        XCTAssertEqual(card.value as? String, "Selected", "a click on the detail reached the board")
        // Under the cards of the first column in sight.
        let column = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1)).withOffset(CGVector(dx: 0, dy: 120))
        column.click()
        XCTAssertTrue(waitGone(detail), "a click outside didn't close the detail")
    }

    /// #1587: in a narrow tab the detail covers the list; the second click of a double-click still runs the row's action.
    func testANarrowTabsDetailCoversTheListAndADoubleClickStillActs() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: #"""
            {"panelAPI":1,"body":{"kind":"list","selection":"single","sections":[{"id":"s","rows":[
              {"id":"r1","title":"First","actions":[{"title":"Run","action":{"verb":"callback","id":"run"}}],
               "detail":{"kind":"detail","title":"First","text":"Steps","actions":\#(Self.detailActions)}},
              {"id":"r2","title":"Second","detail":{"kind":"detail","title":"Second","text":"Other steps"}}]}]}}
            """#)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id, region: .side)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        let row = element("panel-row-r1")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the list never drew")
        row.doubleClick()
        let run = try await callback(1, "the double-click ran the row's action")
        XCTAssertEqual(run["id"] as? String, "run")
        let detail = element("panel-detail"), close = element("panel-detail-close")
        XCTAssertTrue(detail.waitForExistence(timeout: 5), "the click didn't show the detail")
        XCTAssertFalse(element("panel-detail-expand").exists, "a covering detail offers to expand")
        keepScreenshot("list-covering")
        // Arrows still move through the list behind it.
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(text("Other steps", in: detail).waitForExistence(timeout: 5), "the arrow didn't show the next row's detail")
        close.click()
        XCTAssertTrue(waitGone(close), "Close didn't close the detail")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the list didn't come back")
    }

    /// #1693: the row of a closed detail stays selected in a multi-selection list; a click on it opens the detail again, one
    /// on its check doesn't, a ⌘-click adds a row.
    func testAClickOnTheRowOfAClosedDetailOpensItAgain() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: #"""
            {"panelAPI":1,"body":{"kind":"list","selection":"multi","sections":[{"id":"s","rows":[
              {"id":"r1","title":"First","detail":{"kind":"detail","title":"First","text":"Steps"}},
              {"id":"r2","title":"Second"},
              {"id":"r3","title":"Third","check":{"value":false,"action":{"verb":"callback","id":"check"}},
               "detail":{"kind":"detail","title":"Third","text":"Other steps"}}]}]}}
            """#)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id, region: .side)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        let row = element("panel-row-r1"), close = element("panel-detail-close")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the list never drew")
        row.click()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "the click didn't show the detail")
        close.click()
        XCTAssertTrue(waitGone(close), "Close didn't close the detail")
        XCTAssertEqual(row.value as? String, "Selected")
        row.click()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "a click after Close didn't open the detail again")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(close), "Esc didn't close the detail")
        XCUIElement.perform(withKeyModifiers: .command) { element("panel-row-r2").click() }
        XCTAssertEqual(element("panel-row-r2").value as? String, "Selected")
        XCTAssertEqual(row.value as? String, "Selected", "the ⌘-click dropped the closed detail's row")
        XCTAssertFalse(close.exists)

        let checked = element("panel-row-r3")
        checked.click()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "the click didn't show the detail")
        close.click()
        XCTAssertTrue(waitGone(close), "Close didn't close the detail")
        // By place: the row and its check are one element.
        checked.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 8, dy: 0)).click()
        let check = try await callback(1, "the check reached the program")
        XCTAssertEqual(check["id"] as? String, "check")
        XCTAssertFalse(close.exists, "a click on the check opened the detail")
        checked.click()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "a click after the check's didn't open the detail again")
    }

    /// #1587: a wide list with details keeps its width, and room for one while no row is selected.
    func testAWideListKeepsRoomForADetail() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: Self.tree(rows: Self.firstRows))
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        let tab = try await openPanel(in: seed.root.id, region: .main)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        let row = element("panel-row-r1"), placeholder = element("panel-detail-placeholder")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the list never drew")
        // From 900 points: the test's window is that wide only without its sidebar.
        element("sidebar-toggle").click()
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5), "no room for a detail in \(element("workspace").frame)")
        let width = row.frame.width
        row.click()
        XCTAssertTrue(element("panel-detail").waitForExistence(timeout: 5))
        XCTAssertFalse(placeholder.exists)
        // The selected row shows no action buttons (#1488): its actions are in the context menu.
        XCTAssertFalse(element("panel-action-r1-0").exists, "the selected row still draws action buttons")
        XCTAssertEqual(row.frame.width, width, accuracy: 1, "the list resized")
        keepScreenshot("list-split")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5), "Esc didn't bring the empty view back")
        element("panel-row-r2").click()
        XCTAssertTrue(text("No details to show", in: element("workspace")).waitForExistence(timeout: 5), "a row without a detail doesn't say so")
    }

    private static let tableTree = #"""
        {"panelAPI":1,"body":{"kind":"table","id":"issues","selection":"single","sort":[{"column":"updated","descending":true}],
         "columns":[{"id":"title","title":"Issue","sortable":true},{"id":"status","title":"Status","sortable":true},{"id":"labels","title":"Labels"},
                    {"id":"updated","title":"Updated","sortable":true},{"id":"note","title":"Note","width":"large"},{"id":"session","title":"Session"}],
         "sections":[{"id":"open","title":"Open","footer":"A footer longer than the pane is wide wraps in it, for it is held in place while the columns scroll, and what is past the edge could never be read, however far the columns are scrolled to the side.","rows":[
           {"id":"r1","title":"Fix the crash","cells":{"status":{"badges":[{"text":"Todo"}]},"labels":{"badges":[{"text":"mac"},{"text":"ios"}]},
             "note":{"value":{"kind":"text","value":"Since May"}},"session":{"action":{"title":"Start","action":{"verb":"callback","id":"start"}}}},
            "detail":{"kind":"detail","title":"Fix the crash","text":"Steps to reproduce"}},
           {"id":"r2","title":"Add a setting","cells":{"status":{"badges":[{"text":"Done"}]}}}]}]}}
        """#

    /// The sort in the last input the program got.
    private func sentSort() -> [PanelTableSort]? {
        let log = daemon.home.appending(path: "panel-cache/host/prs/events")
        guard let last = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").last,
              let input = try? JSONDecoder().decode(JSONValue.self, from: Data(last.utf8)) else { return nil }
        return PanelTableSort.list(from: input["state"]?["issues"])
    }

    /// A table (#1567): headings sort (the program gets it), resize, move and hide, kept by the daemon; the columns scroll sideways
    /// under the title; a cell's link runs.
    func testATableSortsKeepsItsColumnsAndScrollsSideways() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try installPanel(tree: Self.tableTree)
        launchApp()
        selectRoot(timeout: 20)
        let tab = try await openPanel(in: seed.root.id, region: .main)
        let tabElement = element("tab-\(Surface.panel(tab.id).id)")
        XCTAssertTrue(tabElement.waitForExistence(timeout: 10), "the panel tab never showed")
        tabElement.click()
        let row = element("panel-row-r1")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the table never drew")
        XCTAssertEqual(row.label, "Fix the crash, Status: Todo, Labels: mac, ios, Note: Since May, Session: Start")
        let status = element("panel-heading-status"), labels = element("panel-heading-labels"), session = element("panel-heading-session")
        XCTAssertEqual(element("panel-heading-updated").value as? String, "Sorted descending", "the program's own order")

        func sorted(_ sort: [PanelTableSort]?, _ what: String) async throws {
            _ = try await daemon.poll(what, timeout: .seconds(10)) { sentSort() == sort ? true : nil }
        }
        status.click()
        try await sorted([PanelTableSort(column: "status")], "the program to sort by status")
        XCTAssertTrue(shows(status, "Sorted ascending"), status.debugDescription)
        status.click()
        element("panel-heading-title").click()
        try await sorted([PanelTableSort(column: "status", descending: true), PanelTableSort(column: "title")], "a second sort")
        XCTAssertTrue(shows(status, "Sorted descending, first"), status.debugDescription)

        status.rightClick()
        XCTAssertTrue(app.menuItems["Clear Sorting"].waitForExistence(timeout: 5), "no menu to clear the sort")
        app.menuItems["Clear Sorting"].click()
        try await sorted(nil, "no sort")
        XCTAssertEqual(element("panel-heading-updated").value as? String, "Sorted descending", "the program's own order is back")
        status.click()

        func columns(_ what: String, _ done: @escaping (PanelTableColumns) -> Bool) async throws {
            _ = try await daemon.poll(what, timeout: .seconds(10)) {
                let saved = try await self.daemon.sessions().first { $0.id == seed.root.id }?.panelTabs?.first { $0.id == tab.id }?.tables?["issues"]
                return saved.map(done) == true ? true : nil
            }
        }
        let edge = status.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -4, dy: 0))
        let before = status.frame.width
        edge.click(forDuration: 0.3, thenDragTo: edge.withOffset(CGVector(dx: 40, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        try await columns("a wider status column") { ($0.widths?["status"] ?? 0) > Double(before) + 30 }

        let titleHeading = element("panel-heading-title"), titleWidth = titleHeading.frame.width
        dragTitleEdge(by: 60)
        try await columns("a wider title column") { ($0.widths?["title"] ?? 0) > Double(titleWidth) + 40 }
        XCTAssertGreaterThan(titleHeading.frame.width, titleWidth + 40)

        let middle = CGVector(dx: 0.4, dy: 0.5)
        labels.coordinate(withNormalizedOffset: middle).click(
            forDuration: 0.3, thenDragTo: status.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
        try await columns("labels first") { $0.order?.first == "labels" }
        XCTAssertLessThan(labels.frame.minX, status.frame.minX)

        labels.rightClick()
        XCTAssertTrue(app.menuItems["Note"].waitForExistence(timeout: 5), "no menu to show and hide columns")
        app.menuItems["Labels"].click()
        try await columns("labels hidden") { $0.hidden?["labels"] == true }
        XCTAssertTrue(waitGone(labels, timeout: 5), "a hidden column kept its heading")

        // Over the rows, sideways: the columns move, the title stays.
        let title = element("panel-heading-title").frame, statusX = status.frame.minX
        let group = element("panel-section-open"), groupX = group.frame.minX
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).withOffset(.zero).hover()
        for _ in 0..<4 { app.scrollViews.containing(NSPredicate(format: "identifier == %@", "panel-row-r1")).firstMatch.scroll(byDeltaX: -300, deltaY: 0) }
        XCTAssertLessThan(status.frame.minX, statusX - 20, "the columns didn't scroll")
        XCTAssertEqual(element("panel-heading-title").frame.minX, title.minX, accuracy: 1, "the title's heading moved")
        XCTAssertEqual(group.frame.minX, groupX, accuracy: 1, "the group's header moved with the columns")
        let footer = app.staticTexts.containing(NSPredicate(format: "value BEGINSWITH 'A footer' OR label BEGINSWITH 'A footer'")).firstMatch
        XCTAssertTrue(footer.exists)
        XCTAssertLessThanOrEqual(footer.frame.maxX, app.windows.firstMatch.frame.maxX, "the footer ends outside the pane")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        // Under the end of the title's heading is the one scrolled away: it takes no click there.
        element("panel-heading-title").coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -16, dy: 0)).click()
        try await sorted([PanelTableSort(column: "status"), PanelTableSort(column: "title")], "the click to sort by the title")

        session.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 8, dy: row.frame.midY - session.frame.midY)).click()
        let event = try await callback(1, "the cell's callback")
        XCTAssertEqual(event["id"] as? String, "start")
        XCTAssertFalse(element("panel-detail").exists, "a link's click opened the row's detail")
    }

    private func dragTitleEdge(by distance: CGFloat) {
        let edge = element("panel-heading-title").coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 4, dy: 0))
        edge.click(forDuration: 0.3, thenDragTo: edge.withOffset(CGVector(dx: distance, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
    }
}
