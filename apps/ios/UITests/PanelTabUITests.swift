import XCTest

/// iOS panel tabs (#1422, the Mac's `PanelTabUITests`): the tab is in the title menu with its title and badge; on an
/// iPhone the toolbar splits (segmented in the panel, search in the navigation bar, the primary button and the rest in
/// the pane's bar), a tap on a row with a detail pushes it (Back returns), a tap on one without runs its first action
/// (refused until the verbs land, #1424: the notice says so), long-press shows the row's actions, and the list
/// header's inline form takes typing.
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
              "actions":[{"title":"Archive","symbol":"archivebox","action":{"verb":"callback","id":"archive"}}]}]}]}}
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
    private func openPanel(tree: String? = nil, firstRow: String = "panel-row-r1") async throws -> XCUIApplication {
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
        return app
    }

    func testAnIPhonePanelSplitsItsToolbarPushesADetailAndRunsActions() async throws {
        let app = try await openPanel()

        // The toolbar: segmented in the panel, search in the navigation bar, New and ⋯ in the pane's bar.
        XCTAssertTrue(element(app, "panel-toolbar-state").exists, "the segmented control left the panel")
        XCTAssertTrue(app.searchFields.firstMatch.exists, "no navigation bar search field")
        XCTAssertTrue(element(app, "panel-toolbar-new").exists, "the primary button isn't in the bar")
        element(app, "panel-more").tap()
        XCTAssertTrue(app.collectionViews.buttons["Mine Only"].waitForExistence(timeout: 5), "the toggle isn't in ⋯")
        XCTAssertTrue(app.collectionViews.buttons["Refresh"].exists, "no Refresh in ⋯")
        app.collectionViews.buttons["Mine Only"].tap()

        // A tap on a row with a detail pushes it; Back returns to the list.
        element(app, "panel-row-r1").tap()
        XCTAssertTrue(element(app, "panel-detail-back").waitForExistence(timeout: 10), "the detail didn't push: \(app.debugDescription)")
        XCTAssertTrue(element(app, "panel-detail-field-0").exists, app.debugDescription)
        XCTAssertTrue(element(app, "panel-row-r2").waitForNonExistence(timeout: 5), "the list stayed beside the pushed detail: \(app.debugDescription)")
        element(app, "panel-detail-back").tap()
        XCTAssertTrue(element(app, "panel-row-r2").waitForExistence(timeout: 10), "Back didn't return to the list")

        // Long-press shows the row's actions.
        element(app, "panel-row-r2").press(forDuration: 1.2)
        let archive = app.buttons["Archive"].firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 5), "the long-press menu lacks the row's action")
        archive.tap()
        XCTAssertTrue(element(app, "panel-notice").waitForExistence(timeout: 10), "the refused action said nothing")

        // A tap on a row without a detail runs its first action (the notice again, after a dismiss).
        element(app, "panel-notice").buttons["Dismiss"].tap()
        XCTAssertTrue(element(app, "panel-notice").waitForNonExistence(timeout: 5))
        element(app, "panel-row-r2").tap()
        XCTAssertTrue(element(app, "panel-notice").waitForExistence(timeout: 10), "a tap didn't run the row's action")
        XCTAssertFalse(element(app, "panel-detail-back").exists, "a row without a detail pushed")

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
        let app = try await openPanel(tree: Self.pickerTree)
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

    /// A multi-selection list on an iPhone: Select (⋯) enters edit mode, taps select instead of acting, the toolbar's
    /// button counts the selection ("Close 2") and acting on it ends edit mode.
    func testSelectInTheMoreMenuPicksRowsForAToolbarButton() async throws {
        let app = try await openPanel(tree: Self.multiTree, firstRow: "panel-row-a")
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
        XCTAssertTrue(element(app, "panel-notice").waitForExistence(timeout: 10), "the refused act said nothing")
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
    /// page send the move, which the daemon refuses until callbacks run (#1424): the notice says so and the card
    /// snaps back.
    func testAnIPhoneBoardPagesByColumnAndMovesCards() async throws {
        let app = try await openPanel(tree: Self.boardTree, firstRow: "panel-card-c1")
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
        XCTAssertTrue(element(app, "panel-notice").waitForExistence(timeout: 10), "the refused move said nothing")
        XCTAssertTrue(element(app, "panel-card-c1").waitForExistence(timeout: 10), "the refused move didn't snap the card back")
        element(app, "panel-notice").buttons["Dismiss"].tap()
        XCTAssertTrue(element(app, "panel-notice").waitForNonExistence(timeout: 5))

        // A long-press drag within the page sends the move too.
        element(app, "panel-card-c2").press(forDuration: 0.8, thenDragTo: element(app, "panel-card-c1"),
                                            withVelocity: .slow, thenHoldForDuration: 0.6)
        XCTAssertTrue(element(app, "panel-notice").waitForExistence(timeout: 10), "the dragged move said nothing")
        XCTAssertTrue(element(app, "panel-card-c2").waitForExistence(timeout: 10))
    }

    /// A tap on a grid tile runs its first action (the notice: refused until #1424); long-press shows its actions.
    func testATapOnAGridTileRunsItsFirstAction() async throws {
        let app = try await openPanel(tree: Self.gridTree, firstRow: "panel-tile-t1")
        XCTAssertTrue(element(app, "panel-tile-t2").exists)
        element(app, "panel-tile-t1").tap()
        XCTAssertTrue(element(app, "panel-notice").waitForExistence(timeout: 10), "a tap didn't run the tile's action")

        // Long-press shows the tile's actions.
        element(app, "panel-tile-t1").press(forDuration: 1.2)
        XCTAssertTrue(app.collectionViews.buttons["Archive"].waitForExistence(timeout: 5), "the long-press menu lacks the tile's action")
    }
}
