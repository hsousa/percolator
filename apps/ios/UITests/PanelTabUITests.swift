import XCTest

/// iOS panel tabs (#1422, the Mac's `PanelTabUITests`): the tab is in the title menu with its title and badge; on an
/// iPhone the toolbar splits (segmented in the panel, search in the navigation bar, the primary button and the rest in
/// the pane's bar), a tap on a row with a detail shows it in a sheet, a tap on one without runs its first action
/// (the program's callback runs: `FixtureDaemon.panelRun` logs each event), long-press shows the row's actions, a
/// refused act shows a notice, and the list header's inline form takes typing.
final class PanelTabUITests: PercolatorCompanionUITestCase {
    private static let tree = #"""
        {"panelAPI":1,"badge":{"text":"3","role":"attention"},
         "toolbar":[
           {"kind":"segmented","id":"state","options":[{"value":"open","title":"Open"},{"value":"closed","title":"Closed"}]},
           {"kind":"search","id":"q","placeholder":"Filter"},
           {"kind":"toggle","id":"mine","title":"Mine Only"},
           {"kind":"button","id":"new","title":"New","symbol":"plus","style":"primary","action":{"verb":"refresh"}}],
         "body":{"kind":"list","selection":"single",
           "header":[{"kind":"form","id":"add","fields":[{"kind":"text","id":"title","label":"Title","placeholder":"New item"}],
                      "submit":{"title":"Add","action":{"verb":"callback","id":"add"}}}],
           "sections":[{"id":"open","title":"Open","rows":[
             {"id":"r1","title":"Fix the crash","subtitle":"#12",
              "actions":[{"title":"Open Link","symbol":"arrow.up.right.square","action":{"verb":"open.url","url":"https://example.invalid"}}],
              "detail":{"kind":"detail","title":"Fix the crash","fields":[{"label":"Author","value":"sam"}],"text":"Steps to reproduce"}},
             {"id":"r2","title":"Add a setting",
              "actions":[{"title":"Archive","symbol":"archivebox","action":{"verb":"callback","id":"archive"}}]},
             {"id":"r3","title":"Broken link",
              "actions":[{"title":"Open","action":{"verb":"open.url","url":"ftp://example.invalid"}}]}]}]}}
        """#

    /// A multi-selection list whose toolbar button acts on the selection.
    private static let multiTree = #"""
        {"panelAPI":1,"badge":{"text":"3"},
         "toolbar":[{"kind":"button","id":"close","title":"Close","style":"primary","action":{"verb":"callback","id":"close"}}],
         "body":{"kind":"list","selection":"multi","sections":[{"id":"s","rows":[
           {"id":"a","title":"First","actions":[{"title":"Open","action":{"verb":"callback","id":"open"}}]},
           {"id":"b","title":"Second"},{"id":"c","title":"Third"}]}]}}
        """#

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Paired, the home session shown, its panel tab picked from the title menu (opened by the fixture, so this
    /// client keeps its own tab until one is picked).
    private func openPanel(tree: String? = nil, firstRow: String = "panel-row-r1") async throws -> (XCUIApplication, Fixture) {
        let panel = FixtureSpec.Panel(name: "prs", title: "Pull requests", tree: tree ?? Self.tree)
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], panel: panel))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30), app.debugDescription)
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        openTabsMenu(app)
        let item = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Pull requests")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(item.label.contains("3"), "the title menu's row lacks the panel's badge: \(item.label)")
        item.tap()
        XCTAssertTrue(element(app, firstRow).waitForExistence(timeout: 20), app.debugDescription)
        return (app, fixture)
    }

    /// The callback events the panel's program got so far (`FixtureDaemon.panelRun` logs every run's stdin).
    private func callbacks(_ fixture: Fixture) async -> [[String: Any]] {
        guard let text = try? await harness.readFile(fixture, project: "demo", path: ".git/panel-events") else { return [] }
        return text.split(separator: "\n").compactMap { line in
            guard let input = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let event = input["event"] as? [String: Any], event["kind"] as? String == "callback" else { return nil }
            return event
        }
    }

    /// Waits for the program's `count`th callback (1-based) and returns it.
    private func callback(_ count: Int, of fixture: Fixture, _ what: String) async throws -> [String: Any] {
        var events = await callbacks(fixture)
        for _ in 0 ..< 40 where events.count < count {
            try await Task.sleep(for: .milliseconds(250))
            events = await callbacks(fixture)
        }
        guard events.count >= count else {
            XCTFail("\(what): the program got \(events.count) callbacks, not \(count)")
            return [:]
        }
        return events[count - 1]
    }

    /// Waits until the one pane left the panel for the tab a click opened (#1695).
    private func assertTheNewTabShows(_ app: XCUIApplication, _ what: String) {
        XCTAssertTrue(element(app, "panel-detail-close").waitForNonExistence(timeout: 15), "\(what): the detail's sheet covers the new tab")
        let title = element(app, "workspace.tabs")
        let moved = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND NOT (label CONTAINS %@) AND NOT (label CONTAINS %@)", "Pull requests", "new tab revealed"),
            object: title)
        XCTAssertEqual(XCTWaiter().wait(for: [moved], timeout: 15), .completed, "\(what): the new tab doesn't show: \(app.debugDescription)")
        XCTAssertFalse(element(app, "panel-row-r1").exists, "\(what): the panel is still on screen")
    }

    /// #1695: a callback's `then` and a form's submit open a tab from a detail's sheet: it closes and the tab shows. The
    /// fixture prints the same tree for every run; only a click's callback runs its `then`.
    func testATabOpenedFromADetailsSheetByACallbackOrASubmitShows() async throws {
        let (app, _) = try await openPanel(tree: #"""
            {"panelAPI":1,"badge":{"text":"3"},"then":{"verb":"open.url","url":"https://example.invalid/report"},
             "body":{"kind":"list","selection":"single","sections":[{"id":"s","rows":[
              {"id":"r1","title":"Callback","detail":{"kind":"detail","title":"Callback","text":"Body",
               "actions":[{"title":"Make Report","style":"primary","action":{"verb":"callback","id":"report"}}]}},
              {"id":"r2","title":"Form","detail":{"kind":"form","id":"f","fields":[{"kind":"text","id":"name","label":"Name"}],
               "submit":{"title":"Send Report","action":{"verb":"callback","id":"send"}}}}]}]}}
            """#)
        element(app, "panel-row-r1").tap()
        let make = app.buttons["Make Report"].firstMatch
        XCTAssertTrue(make.waitForExistence(timeout: 10), "the detail didn't open: \(app.debugDescription)")
        make.tap()
        assertTheNewTabShows(app, "a callback")

        openTabsMenu(app)
        let panel = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Pull requests")).firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), app.debugDescription)
        panel.tap()
        XCTAssertTrue(element(app, "panel-row-r2").waitForExistence(timeout: 10), app.debugDescription)
        element(app, "panel-row-r2").tap()
        let send = element(app, "panel-submit")
        XCTAssertTrue(send.waitForExistence(timeout: 10), "the form didn't open: \(app.debugDescription)")
        send.tap()
        assertTheNewTabShows(app, "a submit")
    }

    /// #1659: a detail draws its Markdown, and its link opens a browser tab of the session, not the system browser.
    func testAMarkdownDetailDrawsAndItsLinkStaysInTheApp() async throws {
        let (app, _) = try await openPanel(tree: #"""
            {"panelAPI":1,"badge":{"text":"3"},"body":{"kind":"list","selection":"single","sections":[{"id":"s","rows":[
              {"id":"r1","title":"Issue","detail":{"kind":"detail","title":"Issue","markdown":true,
               "text":"## Steps\n\n- [x] Reproduced\n\n[Report](https://example.invalid/report)\n\n```swift\nlet cut = 1"}}]}]}}
            """#)
        element(app, "panel-row-r1").tap()
        XCTAssertTrue(element(app, "panel-detail-close").waitForExistence(timeout: 10), "the detail didn't open: \(app.debugDescription)")
        let words = NSPredicate(format: "label CONTAINS %@", "Reproduced")
        XCTAssertTrue(app.staticTexts.matching(words).firstMatch.waitForExistence(timeout: 10), "the Markdown never drew: \(app.debugDescription)")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "## Steps")).firstMatch.exists, "the heading shows its source")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        let link = app.links["Report"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), "the link isn't a link: \(app.debugDescription)")
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        assertTheNewTabShows(app, "a link")
        XCTAssertFalse(element(app, "panel-notice").exists, "a link that opened showed a notice")
        XCTAssertEqual(app.state, .runningForeground, "the link left the app")
    }

    /// #1663: a remote image asks before it loads, and the settings take its host back. The host answers nobody, so an allowed
    /// image ends at Try Again.
    func testARemoteImageAsksOnceAndTheSettingsTakeItsHostBack() async throws {
        let (app, _) = try await openPanel(tree: #"""
            {"panelAPI":1,"badge":{"text":"3"},"body":{"kind":"detail","title":"Issue","markdown":true,
             "text":"Before\n\n![The board](https://images.invalid/board.png)"}}
            """#, firstRow: "panel-image-allow-images.invalid")
        let allow = element(app, "panel-image-allow-images.invalid")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        allow.tap()
        XCTAssertTrue(
            element(app, "panel-image-retry-https://images.invalid/board.png").waitForExistence(timeout: 30),
            "the allowed image was never tried: \(app.debugDescription)")

        element(app, "panel-more").tap()
        let settings = app.collectionViews.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "⋯ has no Settings: \(app.debugDescription)")
        settings.tap()
        let remove = element(app, "panel-settings-image-host-remove-images.invalid")
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "the settings don't list the host: \(app.debugDescription)")
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 10), "the host stayed")
        element(app, "panel-settings-sheet-done").tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 10), "a host taken back doesn't ask again: \(app.debugDescription)")
    }

    /// #1656: the source menu stays in the panel and the filter menu has its own button beside ⋯, with its count until cleared.
    func testAnIPhoneKeepsTheSourceMenuInThePanelAndCountsFiltersInTheBar() async throws {
        let (app, _) = try await openPanel(tree: #"""
        {"panelAPI":1,"badge":{"text":"3"},"toolbar":[{"kind":"picker","id":"source","title":"Show","value":"mine","prominent":true,"options":[
            {"value":"mine","title":"Assigned","section":"Issues"},{"value":"next","title":"Roadmap › Next","section":"Roadmap","shortTitle":"Next"}]},
           {"kind":"spacer"},
           {"kind":"menu","id":"filters","title":"Filter","symbol":"line.3.horizontal.decrease.circle","items":[
             {"kind":"toggle","id":"drafts","title":"Drafts Only","value":false,"default":false},
             {"kind":"picker","id":"sort","title":"Sort By","value":"new","options":[{"value":"new","title":"Newest"},{"value":"old","title":"Oldest"}]}]},
           {"kind":"search","id":"q","placeholder":"Filter"}],
         "body":{"kind":"list","selection":"single","sections":[{"id":"open","rows":[{"id":"r1","title":"Fix the crash"}]}]}}
        """#)
        let source = element(app, "panel-toolbar-source"), filters = element(app, "panel-toolbar-filters")
        XCTAssertTrue(source.waitForExistence(timeout: 5) && filters.exists, app.debugDescription)
        XCTAssertLessThan(filters.frame.maxY, source.frame.minY, "the filter menu isn't in the navigation bar")
        source.tap()
        let next = app.collectionViews.buttons["Next"]
        XCTAssertTrue(next.waitForExistence(timeout: 5), app.debugDescription)
        next.tap()
        XCTAssertTrue(shows(source, "Roadmap › Next"), source.debugDescription)

        filters.tap()
        let drafts = app.collectionViews.buttons["Drafts Only"]
        XCTAssertTrue(drafts.waitForExistence(timeout: 5), app.debugDescription)
        drafts.tap()
        XCTAssertTrue(shows(filters, "1 filter active"), filters.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        filters.tap()
        let clear = app.collectionViews.buttons["Clear Filters"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5) && clear.isEnabled, app.debugDescription)
        clear.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (value CONTAINS %@)", "active"), object: filters)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, filters.debugDescription)
    }

    /// Whether `element`'s accessibility value comes to contain `text`.
    private func shows(_ element: XCUIElement, _ text: String) -> Bool {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        return XCTWaiter().wait(for: [shown], timeout: 5) == .completed
    }

    func testAnIPhonePanelSplitsItsToolbarShowsADetailAndRunsActions() async throws {
        let (app, fixture) = try await openPanel()

        // The toolbar: segmented in the panel, search in the navigation bar, New and ⋯ in the pane's bar.
        XCTAssertTrue(element(app, "panel-toolbar-state").exists, "the segmented control left the panel")
        XCTAssertTrue(app.searchFields.firstMatch.exists, "no navigation bar search field")
        XCTAssertTrue(element(app, "panel-toolbar-new").exists, "the primary button isn't in the bar")
        element(app, "panel-more").tap()
        XCTAssertTrue(app.collectionViews.buttons["Mine Only"].waitForExistence(timeout: 5), "the toggle isn't in ⋯")
        XCTAssertTrue(app.collectionViews.buttons["Refresh"].exists, "no Refresh in ⋯")
        app.collectionViews.buttons["Mine Only"].tap()

        // A tap on a row with a detail shows it in a sheet; Close returns to the list.
        element(app, "panel-row-r1").tap()
        XCTAssertTrue(element(app, "panel-detail-close").waitForExistence(timeout: 10), "the detail didn't open: \(app.debugDescription)")
        XCTAssertTrue(element(app, "panel-detail-field-0").exists, app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        element(app, "panel-detail-close").tap()
        XCTAssertTrue(element(app, "panel-row-r2").waitForExistence(timeout: 10), "Close didn't return to the list")

        // Long-press shows the row's actions.
        element(app, "panel-row-r2").press(forDuration: 1.2)
        let archive = app.buttons["Archive"].firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 5), "the long-press menu lacks the row's action")
        archive.tap()
        let archived = try await callback(1, of: fixture, "the menu's Archive")
        XCTAssertEqual(archived["id"] as? String, "archive")

        // A tap on a row without a detail runs its first action.
        element(app, "panel-row-r2").tap()
        let tapped = try await callback(2, of: fixture, "a tap on the row")
        XCTAssertEqual(tapped["id"] as? String, "archive")
        XCTAssertFalse(element(app, "panel-detail-close").exists, "a row without a detail opened one")
        XCTAssertFalse(element(app, "panel-notice").exists, "a callback that ran showed a notice")

        // An act the daemon refuses (not an http(s) link) says why; Dismiss hides it.
        element(app, "panel-row-r3").tap()
        XCTAssertTrue(element(app, "panel-notice").waitForExistence(timeout: 10), "the refused action said nothing")
        element(app, "panel-notice").buttons["Dismiss"].tap()
        XCTAssertTrue(element(app, "panel-notice").waitForNonExistence(timeout: 5))

        // The header's inline form takes typing.
        let field = element(app, "panel-field-title")
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.tap()
        field.typeText("Third")
        XCTAssertEqual(field.value as? String, "Third")
    }

    /// A toolbar of one picker over a list.
    private static let pickerTree = #"""
        {"panelAPI":1,"badge":{"text":"3"},
         "toolbar":[{"kind":"picker","id":"label","title":"Label","value":"all",
                     "options":[{"value":"all","title":"All labels"},{"value":"bug","title":"Bug"}]}],
         "body":{"kind":"list","sections":[{"id":"s","rows":[{"id":"r1","title":"First"}]}]}}
        """#

    /// A toolbar picker (#1493): on an iPhone ⋯ names it by its title; at regular width (iPad) it sits in the panel's bar
    /// with only its value drawn, and VoiceOver still reads its title and value.
    func testAToolbarPickerIsNamedInTheMenuAndKeepsItsLabelInTheBar() async throws {
        let (app, _) = try await openPanel(tree: Self.pickerTree)
        element(app, "panel-more").tap()
        let submenu = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Label")).firstMatch
        XCTAssertTrue(submenu.waitForExistence(timeout: 5), "⋯ doesn't name the picker: \(app.debugDescription)")
        submenu.tap()
        let option = app.collectionViews.buttons["All labels"]
        XCTAssertTrue(option.waitForExistence(timeout: 5), "the submenu lacks the options: \(app.debugDescription)")
        option.tap()
        XCTAssertTrue(option.waitForNonExistence(timeout: 5))
        app.buttons["debug.sizeClass"].tap()
        let picker = element(app, "panel-toolbar-label")
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "no picker in the bar: \(app.debugDescription)")
        let spoken = "\(picker.label) \(picker.value as? String ?? "")"
        XCTAssertTrue(spoken.contains("Label"), "the picker lost its title: \(spoken)")
        XCTAssertTrue(spoken.contains("All labels"), "the picker lost its value: \(spoken)")
    }

    /// #1568: Configure on an empty panel opens its settings; the level picks the file, Reset removes the key, and ⋯ > Settings
    /// opens the same sheet.
    func testConfigureOpensTheSettingsAndEachLevelWritesItsFile() async throws {
        let tree = #"{"panelAPI":1,"badge":{"text":"3"},"body":{"kind":"empty","title":"Not set up","action":{"title":"Configure","action":{"verb":"settings.open"}}}}"#
        let (app, fixture) = try await openPanel(tree: tree, firstRow: "panel-action-empty-0")
        func waitForFile(_ path: String, holds: Bool) async throws {
            for _ in 0 ..< 40 {
                let text = (try? await harness.readFile(fixture, project: "demo", path: path)) ?? ""
                if text.contains("paused") == holds { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("\(path) \(holds ? "lacks" : "still has") the refresh mode")
        }
        element(app, "panel-action-empty-0").tap()
        let done = element(app, "panel-settings-sheet-done")
        XCTAssertTrue(done.waitForExistence(timeout: 10), "Configure didn't open the settings: \(app.debugDescription)")
        let level = element(app, "panel-settings-level")
        XCTAssertTrue(level.waitForExistence(timeout: 10), app.debugDescription)
        level.buttons["Shared"].tap()
        element(app, "panel-settings-refresh").tap()
        let pause = app.buttons["Pause while hidden"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 5), app.debugDescription)
        pause.tap()
        try await waitForFile(".percolator.json", holds: true)
        try await waitForFile(".percolator.local.json", holds: false)
        let reset = element(app, "panel-settings-refresh-reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 10), "no Reset for a value set here")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        reset.tap()
        try await waitForFile(".percolator.json", holds: false)
        XCTAssertTrue(reset.waitForNonExistence(timeout: 10), "the Reset stayed")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "Done didn't close the settings")

        element(app, "panel-more").tap()
        let settings = app.collectionViews.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "⋯ has no Settings: \(app.debugDescription)")
        settings.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 10), "⋯ > Settings didn't open the settings")
    }

    private static let slowTree = #"""
        {"panelAPI":1,"badge":{"text":"3"},"toolbar":[{"kind":"toggle","id":"slow","title":"Slow"}],
         "body":{"kind":"list","sections":[{"id":"s","rows":[{"id":"r1","title":"First"}]}]}}
        """#

    /// While a run the person caused goes, the title menu says so (#1539; its icon is the spinner), then stops.
    func testTheTitleSaysAPanelIsUpdatingWhileItsRunGoes() async throws {
        let (app, _) = try await openPanel(tree: Self.slowTree)
        let title = element(app, "workspace.tabs")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let updating = NSPredicate(format: "label CONTAINS %@", "Updating")
        let settled = NSCompoundPredicate(notPredicateWithSubpredicate: updating)
        await fulfillment(of: [expectation(for: settled, evaluatedWith: title)], timeout: 10)
        element(app, "panel-more").tap()
        let slow = app.collectionViews.buttons["Slow"]
        XCTAssertTrue(slow.waitForExistence(timeout: 5), app.debugDescription)
        slow.tap()
        await fulfillment(of: [expectation(for: updating, evaluatedWith: title)], timeout: 5)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        await fulfillment(of: [expectation(for: settled, evaluatedWith: title)], timeout: 15)
        XCTAssertTrue(title.label.contains("Pull requests"), title.label)
    }

    /// A multi-selection list on an iPhone: Select (⋯) enters edit mode, taps select instead of acting, the toolbar's
    /// button counts the selection ("Close 2") and acting on it ends edit mode.
    func testSelectInTheMoreMenuPicksRowsForAToolbarButton() async throws {
        let (app, fixture) = try await openPanel(tree: Self.multiTree, firstRow: "panel-row-a")
        element(app, "panel-more").tap()
        let select = app.collectionViews.buttons["Select"]
        XCTAssertTrue(select.waitForExistence(timeout: 5), app.debugDescription)
        select.tap()
        let done = element(app, "panel-select-done")
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Select didn't enter edit mode")
        XCTAssertFalse(element(app, "panel-toolbar-close").exists, "the primary button stayed in the bar beside Done")

        element(app, "panel-row-a").tap()
        element(app, "panel-row-b").tap()
        XCTAssertFalse(element(app, "panel-notice").exists, "a tap in edit mode ran the row's action")

        element(app, "panel-more").tap()
        let close = app.collectionViews.buttons["Close 2"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "the toolbar button doesn't count the selection: \(app.debugDescription)")
        close.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "acting on the selection kept edit mode")
        let closed = try await callback(1, of: fixture, "Close 2")
        XCTAssertEqual(closed["id"] as? String, "close")
        XCTAssertEqual(closed["rows"] as? [String], ["a", "b"], "the button didn't act on the selection")
    }

    /// A board (#1423): to do (c1, c2), doing (d1), a locked done, an empty later.
    private static let boardTree = #"""
        {"panelAPI":1,"badge":{"text":"3"},"body":{"kind":"board","move":"move","columns":[
          {"id":"todo","title":"To do","tint":"#8E24AA","cards":[{"id":"c1","title":"Write the spec"},{"id":"c2","title":"Review"}]},
          {"id":"doing","title":"Doing","limit":1,"cards":[{"id":"d1","title":"Ship it"}]},
          {"id":"done","title":"Done","droppable":false,"cards":[]},
          {"id":"later","title":"Later","emptyText":"Nothing yet","cards":[]}]}}
        """#

    /// A grid (#1423) whose first tile has an action.
    private static let gridTree = #"""
        {"panelAPI":1,"badge":{"text":"3"},"body":{"kind":"grid","tiles":[
          {"id":"t1","title":"Release notes","icon":{"symbol":"doc.text"},
           "actions":[{"title":"Archive","action":{"verb":"callback","id":"archive"}}]},
          {"id":"t2","title":"Changelog"}]}}
        """#

    /// An iPhone board shows one column per page under a column picker; "Move to…" and a long-press drag within the
    /// page send the move to the program, whose tree (unchanged) then decides where the card is.
    func testAnIPhoneBoardPagesByColumnAndMovesCards() async throws {
        let (app, fixture) = try await openPanel(tree: Self.boardTree, firstRow: "panel-card-c1")
        XCTAssertTrue(element(app, "panel-card-c2").exists)
        XCTAssertFalse(element(app, "panel-card-d1").exists, "an iPhone board drew more than one column")
        let picker = element(app, "panel-board-picker")
        XCTAssertTrue(picker.exists, "no column picker: \(app.debugDescription)")

        // The picker switches the page.
        picker.buttons["Doing"].tap()
        XCTAssertTrue(element(app, "panel-card-d1").waitForExistence(timeout: 5), "the picker didn't show the column")
        XCTAssertFalse(element(app, "panel-card-c1").exists)
        picker.buttons["Later"].tap()
        XCTAssertTrue(app.staticTexts["Nothing yet"].waitForExistence(timeout: 5), "the empty column's text is missing")
        picker.buttons["To do"].tap()
        let card = element(app, "panel-card-c1")
        XCTAssertTrue(card.waitForExistence(timeout: 5))

        // "Move to…" offers the droppable columns but its own and the locked one. While a draggable card's menu is
        // open the app never reports idle: each menu step waits XCUITest's 60 s (a tile's menu doesn't).
        card.press(forDuration: 1.2)
        let moveTo = app.collectionViews.buttons["Move to…"]
        XCTAssertTrue(moveTo.waitForExistence(timeout: 5), "the card's menu has no Move to…: \(app.debugDescription)")
        moveTo.tap()
        // Menu items by the menu's collection view: the picker's segments carry the same titles.
        let later = app.collectionViews.buttons["Later"]
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        XCTAssertTrue(app.collectionViews.buttons["Doing"].exists)
        XCTAssertFalse(app.collectionViews.buttons["Done"].exists, "Move to… offered the locked column")
        later.tap()
        let moved = try await callback(1, of: fixture, "Move to… Later")
        XCTAssertEqual(moved["id"] as? String, "move")
        let move = moved["move"] as? [String: Any]
        XCTAssertEqual(move?["card"] as? String, "c1")
        XCTAssertEqual(move?["to"] as? String, "later")
        XCTAssertTrue(element(app, "panel-card-c1").waitForExistence(timeout: 10), "the program's tree didn't put the card back in To do")

        // A long-press drag within the page sends the move too.
        element(app, "panel-card-c2").press(forDuration: 0.8, thenDragTo: element(app, "panel-card-c1"),
                                            withVelocity: .slow, thenHoldForDuration: 0.6)
        let dragged = try await callback(2, of: fixture, "the drag")
        XCTAssertEqual((dragged["move"] as? [String: Any])?["card"] as? String, "c2")
        XCTAssertTrue(element(app, "panel-card-c2").waitForExistence(timeout: 10))
    }

    /// A tap on a grid tile runs its first action (the program's callback); long-press shows its actions.
    func testATapOnAGridTileRunsItsFirstAction() async throws {
        let (app, fixture) = try await openPanel(tree: Self.gridTree, firstRow: "panel-tile-t1")
        XCTAssertTrue(element(app, "panel-tile-t2").exists)
        element(app, "panel-tile-t1").tap()
        let tapped = try await callback(1, of: fixture, "a tap on the tile")
        XCTAssertEqual(tapped["id"] as? String, "archive")

        // Long-press shows the tile's actions.
        element(app, "panel-tile-t1").press(forDuration: 1.2)
        XCTAssertTrue(app.collectionViews.buttons["Archive"].waitForExistence(timeout: 5), "the long-press menu lacks the tile's action")
    }

    /// #1566: a tap on a card with a detail shows it instead of running its action; closed, the board is at the same column.
    func testATapOnACardShowsItsDetailAndClosingKeepsItsColumn() async throws {
        let tree = #"""
            {"panelAPI":1,"badge":{"text":"3"},"body":{"kind":"board","columns":[
              {"id":"todo","title":"To do","cards":[{"id":"c1","title":"Write the spec"}]},
              {"id":"doing","title":"Doing","cards":[
                {"id":"d1","title":"Ship it","actions":[{"title":"Archive","action":{"verb":"callback","id":"archive"}}],
                 "detail":{"kind":"detail","fields":[{"label":"Author","value":"sam"}],"text":"Steps"}}]}]}}
            """#
        let (app, fixture) = try await openPanel(tree: tree, firstRow: "panel-card-c1")
        element(app, "panel-board-picker").buttons["Doing"].tap()
        let card = element(app, "panel-card-d1")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        XCTAssertTrue(element(app, "panel-detail-close").waitForExistence(timeout: 10), "the detail didn't open: \(app.debugDescription)")
        XCTAssertTrue(element(app, "panel-detail-field-0").exists, app.debugDescription)
        element(app, "panel-detail-close").tap()
        XCTAssertTrue(card.waitForExistence(timeout: 10), "Close didn't return to the card's column")
        XCTAssertFalse(element(app, "panel-card-c1").exists, "closing returned to the first column")
        let events = await callbacks(fixture)
        XCTAssertTrue(events.isEmpty, "the tap ran the card's action")
    }

    /// #1587: neither a swipe nor Close loses what was typed in a detail's form without asking, and an action's confirmation
    /// shows over the sheet.
    func testADetailsSheetKeepsTypedValuesAndShowsConfirmations() async throws {
        let (app, fixture) = try await openPanel(tree: #"""
            {"panelAPI":1,"badge":{"text":"3"},"body":{"kind":"list","selection":"single","sections":[{"id":"s","rows":[
              {"id":"r1","title":"Reply","detail":{"kind":"form","id":"f","fields":[{"kind":"text","id":"t","label":"Text"}],
                "submit":{"title":"Send","action":{"verb":"callback","id":"send"}}}},
              {"id":"r2","title":"Issue","detail":{"kind":"detail","title":"Issue","text":"Steps","actions":[
                {"title":"Remove","style":"primary","action":{"verb":"callback","id":"remove"},
                 "confirm":{"title":"Remove it?","button":"Remove Now"}}]}}]}]}}
            """#)
        element(app, "panel-row-r1").tap()
        let field = element(app, "panel-field-t"), close = element(app, "panel-detail-close")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the form didn't open: \(app.debugDescription)")
        field.tap()
        field.typeText("typed")
        let bar = close.coordinate(withNormalizedOffset: CGVector(dx: 3, dy: 0.5))
        bar.press(forDuration: 0.1, thenDragTo: bar.withOffset(CGVector(dx: 0, dy: 700)))
        let discard = app.buttons["Discard"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "a swipe didn't ask: \(app.debugDescription)")
        // The question has no Keep Editing button here: a tap outside keeps the values.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.75)).tap()
        XCTAssertTrue(discard.waitForNonExistence(timeout: 5))
        XCTAssertTrue(field.waitForExistence(timeout: 5), "a swipe dropped the form")
        XCTAssertEqual(field.value as? String, "typed", "a swipe lost the typed value")
        close.tap()
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "Close didn't ask: \(app.debugDescription)")
        discard.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Discard didn't close the sheet")

        element(app, "panel-row-r2").tap()
        let remove = element(app, "panel-action-detail-0")
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "the action isn't in the sheet's bar: \(app.debugDescription)")
        remove.tap()
        let now = app.buttons["Remove Now"].firstMatch
        XCTAssertTrue(now.waitForExistence(timeout: 5), "no confirmation over the sheet: \(app.debugDescription)")
        now.tap()
        let removed = try await callback(1, of: fixture, "the confirmed action")
        XCTAssertEqual(removed["id"] as? String, "remove")
    }

    private static let tableTree: String = {
        let rows = (1 ... 30).map { index in
            """
            {"id":"r\(index)","title":"Issue \(index)","cells":{"status":{"badges":[{"text":"Todo"}]},"note":{"value":{"kind":"text","value":"Since May"}},
              "session":{"action":{"title":"Start","action":{"verb":"callback","id":"start"}}}}}
            """
        }
        return """
            {"panelAPI":1,"badge":{"text":"3"},"body":{"kind":"table","id":"issues",
             "columns":[{"id":"title","title":"Issue"},{"id":"status","title":"Status","sortable":true},{"id":"note","title":"Note","width":"large"},
                        {"id":"owner","title":"Owner","width":"large"},{"id":"session","title":"Session","width":"large"},{"id":"more","title":"More","width":"large"}],
             "sections":[{"id":"open","title":"Open","rows":[\(rows.joined(separator: ","))]}]}}
            """
    }()

    /// A table (#1567) on an upright iPhone: rows built from the cells, a cell's action in the row's menu.
    func testATableShowsRowsOnAnUprightIPhone() async throws {
        let (app, fixture) = try await openPanel(tree: Self.tableTree)
        let row = element(app, "panel-row-r1")
        XCTAssertFalse(element(app, "panel-heading-status").exists, "columns in an iPhone's width")
        XCTAssertTrue(row.label.contains("Todo") && row.label.contains("Since May"), row.label)
        row.press(forDuration: 1.2)
        let start = app.collectionViews.buttons["Start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5), "the row's menu lacks its cell's action")
        start.tap()
        _ = try await callback(1, of: fixture, "the cell's action in the menu")
    }

    /// A table where its columns fit: a heading sorts, the menu hides a column, the headings and the group's stay on top and the
    /// titles at the side. On its side from the start: turned while it runs, XCUITest waits 60 s a step for an app that is idle.
    func testATableShowsColumnsOnAnIPhoneOnItsSide() async throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let (app, _) = try await openPanel(tree: Self.tableTree)
        let row = element(app, "panel-row-r1"), status = element(app, "panel-heading-status")
        XCTAssertTrue(status.waitForExistence(timeout: 5), "no columns in a wide pane: \(app.debugDescription)")
        XCTAssertTrue(row.label.contains("Status: Todo"), row.label)
        keepScreenshot(app, "table")
        status.tap()
        XCTAssertTrue(shows(status, "Sorted ascending"), status.debugDescription)

        let title = element(app, "panel-heading-title"), group = element(app, "panel-section-open")
        let (titleAt, statusAt) = (title.frame, status.frame)
        let from = row.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 500, dy: 0))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: -120, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertLessThan(status.frame.minX, statusAt.minX - 40, "the columns didn't scroll")
        XCTAssertEqual(title.frame.minX, titleAt.minX, accuracy: 1, "the title's heading moved")
        keepScreenshot(app, "table-sideways")

        let down = element(app, "panel-row-r4").coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 300, dy: 0))
        down.press(forDuration: 0.05, thenDragTo: down.withOffset(CGVector(dx: 0, dy: -120)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertFalse(row.exists && row.isHittable, "the rows didn't scroll")
        XCTAssertEqual(title.frame.minY, titleAt.minY, accuracy: 1, "the headings scrolled away")
        XCTAssertGreaterThan(group.frame.minY, titleAt.minY, "the group's header scrolled away")
        keepScreenshot(app, "table-down")

        title.press(forDuration: 1.2)
        let hide = app.collectionViews.buttons["Status"]
        XCTAssertTrue(hide.waitForExistence(timeout: 5), "no menu of columns: \(app.debugDescription)")
        hide.tap()
        XCTAssertTrue(status.waitForNonExistence(timeout: 10), "a hidden column kept its heading")
    }

    private func keepScreenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        (shot.name, shot.lifetime) = (name, .keepAlways)
        add(shot)
    }
}
