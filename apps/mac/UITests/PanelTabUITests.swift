import PercolatorClient
import PercolatorProtocol
import XCTest

/// Panel tabs (#1419, ADR 0050): a host panel's list draws with its title and badge on the tab, a row shows its detail,
/// a row action reaches the daemon (refused until the verbs land, #1424: the notice says so), a folder change redraws,
/// a failed run keeps the tree under a banner, and a removed panel offers Remove. Grid and board (#1421): tiles select,
/// a card dragged or moved by menu snaps back when the daemon refuses the move.
final class PanelTabUITests: PercolatorUITestCase {
    /// The fixture panel prints `tree.json` from its own folder: no executable of its own (a shell from the system).
    private func installPanel(tree: String) throws -> URL {
        let folder = daemon.home.appending(path: "panels/prs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.manifest(run: #"["/bin/sh","-c","cat \"$PERCOLATOR_PANEL_DIR/tree.json\""]"#)
            .write(to: folder.appending(path: "panel.json"), atomically: true, encoding: .utf8)
        try tree.write(to: folder.appending(path: "tree.json"), atomically: true, encoding: .utf8)
        return folder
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
        {"id":"r2","title":"Add a setting"}
        """#

    private func openPanel(in session: SessionID) async throws -> PanelTab {
        let (client, _) = try await daemon.connect()
        let answer = try await client.request(.panelOpen(PanelOpenParams(sessionID: session, panel: "prs")))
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

    func testAHostPanelDrawsReactsRedrawsFailsAndGoes() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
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

        // Double-click runs the row's first action; it reaches the daemon, which can't run verbs yet (#1424): the
        // notice says why.
        first.doubleClick()
        XCTAssertTrue(element("panel-notice").waitForExistence(timeout: 10), "the refused action said nothing")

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
        let home = seed.root.id
        _ = try await daemon.poll("the panel tab left the session", timeout: .seconds(10)) {
            try await daemon.sessions().first { $0.id == home }?.panelTabs?.isEmpty ?? true ? true : nil
        }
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

        // Submit reaches the daemon, which can't run callbacks yet (#1424): the notice says so, the value stays.
        submit.click()
        XCTAssertTrue(element("panel-notice").waitForExistence(timeout: 10), "the refused submit said nothing")
        XCTAssertEqual(name.value as? String, "feature/forms", "a refused submit lost the typed value")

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

    func testAGridSelectsATileAndABoardCardMovesAndSnapsBackWhenRefused() async throws {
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

        // A drag onto another column sends the move; the daemon can't run callbacks yet (#1424): the notice says so and
        // the card snaps back.
        card.click(forDuration: 0.5, thenDragTo: element("panel-card-d1"), withVelocity: .slow, thenHoldForDuration: 0.6)
        XCTAssertTrue(element("panel-notice").waitForExistence(timeout: 10), "the refused move said nothing")
        let backHome = todo.descendants(matching: .any).matching(identifier: "panel-card-c1").firstMatch
        XCTAssertTrue(backHome.waitForExistence(timeout: 10), "the refused move didn't snap the card back")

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
        XCTAssertTrue(todo.descendants(matching: .any).matching(identifier: "panel-card-c1").firstMatch.waitForExistence(timeout: 10),
                      "the refused menu move didn't snap the card back")
    }
}
