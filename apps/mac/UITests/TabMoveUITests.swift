import PercolatorProtocol
import XCTest

/// Dragging tabs between regions (#265) against a live drag: drops on another region's tab bar, a collapsed region's
/// drop area (the rect it opens at), a collapsed region's toolbar toggle, a body hosting AppKit views (terminal, browser surface), same-region reorder,
/// a drop outside every zone. The overlay during a held drag is not asserted: XCUI can't query mid-drag and the runner
/// may not post raw mouse events (`CGPreflightPostEventAccess` false in the VM); only its absence when idle/after.
/// Also the tab context menu's Move to Main/Bottom/Side, state surviving a move (live terminal, loaded page), and an
/// emptied bottom/side collapsing when its last tab leaves (move) or closes.
final class TabMoveUITests: PercolatorUITestCase {
    /// The seeded root session with a Diff tab in main (main = agent, Diff); bottom and side collapsed.
    private func launchWithDiff(extra ops: [LayoutOp] = []) async throws -> SessionID {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let session = seed.root.id
        try await daemon.withConnection { client, _ in
            _ = try await client.applyLayout(.openTab(.diff, in: .main, at: nil), to: session)
            if !ops.isEmpty { _ = try await client.applyLayout(ops, to: session) }
        }
        launchApp()
        selectRoot(timeout: 20)
        waitForRootTitle()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        return session
    }

    private func layout(of session: SessionID) async throws -> SessionLayout {
        let found = try await daemon.sessions().first { $0.id == session }
        return try XCTUnwrap(found?.effectiveLayout, "no session \(session)")
    }

    /// Waits until the daemon's layout of `session` satisfies `condition`.
    @discardableResult
    private func waitForLayout(
        _ what: String, of session: SessionID, timeout: Duration = .seconds(10), _ condition: @escaping (SessionLayout) -> Bool
    ) async throws -> SessionLayout {
        try await daemon.poll(what, timeout: timeout) {
            let layout = try await self.layout(of: session)
            return condition(layout) ? layout : nil
        }
    }

    /// The tab's title (drags start on it).
    private func tabTitle(_ surface: String) -> XCUIElement {
        let tab = element("tab-\(surface)")
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "no tab \(surface)")
        let title = tab.staticTexts.firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), "tab \(surface) has no title")
        return title
    }

    private func center(_ element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    /// A point of the workspace at normalized offset (`across`, `down`).
    private func workspacePoint(_ across: CGFloat, _ down: CGFloat) -> XCUICoordinate {
        element("workspace").coordinate(withNormalizedOffset: CGVector(dx: across, dy: down))
    }

    /// A workspace point `inset` points in from its trailing edge, at height fraction `height`.
    private func trailingEdge(inset: CGFloat, height: CGFloat) -> XCUICoordinate {
        let workspace = element("workspace")
        return workspace.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: height)).withOffset(CGVector(dx: -inset, dy: 0))
    }

    /// A mouse drag from `source`'s centre. `click(forDuration:thenDragTo:)` on coordinates: the `press(…withVelocity:
    /// thenHoldForDuration:)` variant reaches no SwiftUI drag on macOS (VM lane, nothing moved), and the element form
    /// refuses a tab title inside the tab bar's scroll view as "not hittable". Holds at the target before the release: the
    /// workspace drop leaf exists only once the app saw the drag start, which a loaded VM shows late (#789: a drop on
    /// the workspace released at once moved nothing under memory pressure).
    private func drag(_ source: XCUIElement, to target: XCUICoordinate) {
        center(source).click(forDuration: 0.3, thenDragTo: target, withVelocity: .default, thenHoldForDuration: 0.5)
    }

    private func assertNoOverlay(_ when: String) {
        for id in ["tab-drop-tint", "tab-drop-insertion"] {
            waitUntilGone(id, timeout: 3)
            XCTAssertFalse(element(id).exists, "\(id) shown \(when)")
        }
    }

    // MARK: Drops

    /// (b) A tab dropped on the leading part of another region's first tab moves there, before it, selected.
    func testATabDroppedOnTheSideStripMovesThere() async throws {
        let session = try await launchWithDiff(extra: [.openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)])
        XCTAssertTrue(element("side-region").waitForExistence(timeout: 10))
        assertNoOverlay("while idle")
        // The tab, not its title: a short tab's middle is near its title's start.
        drag(tabTitle("diff"), to: element("tab-files").coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)))
        let layout = try await waitForLayout("Diff moved to the side", of: session) { $0.side.contains(.diff) }
        XCTAssertFalse(layout.main.contains(.diff))
        XCTAssertEqual(layout.side, [.diff, .files], "a drop on the first tab's leading part lands before it")
        assertSelectedTab("tab-diff", in: "side-region")
        assertNoOverlay("after the drop")
    }

    /// The focused region's selected tab drags by its icon, where its close button is.
    func testTheSelectedTabDragsByItsIcon() async throws {
        let session = try await launchWithDiff(extra: [.openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)])
        tabTitle("diff").click()
        let close = element("tab-close-diff")
        XCTAssertTrue(close.waitForExistence(timeout: 5), "the focused tab has no close button")
        drag(close, to: tabTitle("files").coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
        try await waitForLayout("Diff in the side", of: session) { $0.side.contains(.diff) && !$0.main.contains(.diff) }
    }

    /// (b) A drop on the trailing part of another region's last tab lands after it.
    func testATabDroppedAfterTheSideStripsLastTabLandsAtTheEnd() async throws {
        let session = try await launchWithDiff(extra: [.openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)])
        XCTAssertTrue(element("side-region").waitForExistence(timeout: 10))
        drag(tabTitle("diff"), to: tabTitle("files").coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        let layout = try await waitForLayout("Diff moved to the side", of: session) { $0.side.contains(.diff) }
        XCTAssertEqual(layout.side, [.files, .diff], "a drop on the last tab's trailing part lands after it")
    }

    /// (c) A drop on the collapsed side's area (the would-be side, well inside it, not just its edge) moves the tab
    /// there and opens the side.
    func testADropOnTheCollapsedSideAreaOpensTheSide() async throws {
        let session = try await launchWithDiff()
        XCTAssertFalse(element("side-region").exists)
        // The side opens at least 220 wide (`SideRegionWidth`): 160 in from the trailing edge is inside its area.
        drag(tabTitle("diff"), to: trailingEdge(inset: 160, height: 0.5))
        let layout = try await waitForLayout("Diff moved to the opened side", of: session) { $0.side.contains(.diff) && !$0.sideCollapsed }
        XCTAssertFalse(layout.main.contains(.diff))
        XCTAssertTrue(element("side-region").waitForExistence(timeout: 10))
        assertSelectedTab("tab-diff", in: "side-region")
        assertNoOverlay("after the drop")
    }

    /// (c) A drop on the collapsed bottom's area moves the tab there and opens the bottom.
    func testADropOnTheCollapsedBottomAreaOpensTheBottom() async throws {
        let session = try await launchWithDiff()
        XCTAssertFalse(element("bottom-region").exists)
        // The bottom opens at least 80 tall (`TabDropFrames.panelHeight`): 60 up from the foot is inside its area.
        drag(tabTitle("diff"), to: workspacePoint(0.4, 1).withOffset(CGVector(dx: 0, dy: -60)))
        let layout = try await waitForLayout("Diff moved to the opened bottom", of: session) { $0.bottom.contains(.diff) && !$0.bottomCollapsed }
        XCTAssertFalse(layout.main.contains(.diff))
        XCTAssertTrue(element("bottom-region").waitForExistence(timeout: 10))
    }

    /// (d) A drop on the collapsed bottom's toolbar toggle moves the tab there and opens the bottom.
    func testADropOnTheCollapsedBottomToggleOpensTheBottom() async throws {
        let session = try await launchWithDiff()
        let toggle = app.toolbars.buttons["Toggle Bottom Region"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no Toggle Bottom Region in the toolbar")
        drag(tabTitle("diff"), to: center(toggle))
        let layout = try await waitForLayout("Diff moved to the opened bottom", of: session) { $0.bottom.contains(.diff) && !$0.bottomCollapsed }
        XCTAssertFalse(layout.main.contains(.diff))
        XCTAssertTrue(element("bottom-region").waitForExistence(timeout: 10))
    }

    /// (d) Same for the side's toggle.
    func testADropOnTheCollapsedInspectorToggleOpensTheSide() async throws {
        let session = try await launchWithDiff()
        let toggle = app.toolbars.buttons["Toggle Side Region"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no Toggle Side Region in the toolbar")
        drag(tabTitle("diff"), to: center(toggle))
        let layout = try await waitForLayout("Diff moved to the opened side", of: session) { $0.side.contains(.diff) && !$0.sideCollapsed }
        XCTAssertFalse(layout.main.contains(.diff))
        XCTAssertTrue(element("side-region").waitForExistence(timeout: 10))
        assertSelectedTab("tab-diff", in: "side-region")
    }

    /// (e) Same-region reorder still works: Diff dropped on the agent tab lands before it.
    func testSameStripReorderStillWorks() async throws {
        let session = try await launchWithDiff()
        let before = try await layout(of: session)
        let agent = try XCTUnwrap(before.main.first { if case .agent = $0 { true } else { false } })
        XCTAssertEqual(before.main, [agent, .diff])
        // The agent tab's leading part: the slot before it.
        let agentTitle = tabTitle(agent.id)
        drag(tabTitle("diff"), to: agentTitle.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)))
        try await waitForLayout("Diff reordered before the agent", of: session) { $0.main == [.diff, agent] }
    }

    /// (g) A drop on a body hosting a live terminal (NSView) reaches the workspace's destination.
    func testADropOnATerminalBodyMovesTheTabThere() async throws {
        let session = try await launchWithDiff()
        app.typeKey("t", modifierFlags: .command)
        let terminalTab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-terminal:'")).firstMatch
        XCTAssertTrue(terminalTab.waitForExistence(timeout: 20))
        let panel = element("bottom-region")
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        // The terminal's body, well below the panel's tab bar and left of the collapsed side's drop area (its default
        // half of the workspace starts at the panel's centre).
        drag(tabTitle("diff"), to: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.7)))
        let layout = try await waitForLayout("Diff moved into the bottom", of: session) { $0.bottom.contains(.diff) }
        XCTAssertFalse(layout.main.contains(.diff))
    }

    /// (g) A drop on a body showing a loaded page (the browser host's CEF surface, a layer-hosting view of its own)
    /// moves the tab there.
    func testADropOnABrowserBodyMovesTheTabThere() async throws {
        try requireEmbeddedBrowserHost()
        let server = try FixtureHTTPServer(html: "<!doctype html><html><head><title>Drop Fixture</title></head><body><p>Fixture body</p></body></html>")
        try await server.start()
        addTeardownBlock { server.stop() }
        let session = try await launchWithDiff()
        addTab("browser")
        let field = element("browser-url-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(element("browser-empty").waitForExistence(timeout: 5))
        field.typeText(server.url + "\r")
        let browserTab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-browser:'")).firstMatch
        XCTAssertTrue(browserTab.waitForExistence(timeout: 10))
        XCTAssertTrue(browserTab.staticTexts["Drop Fixture"].waitForExistence(timeout: 20), "the page didn't load")
        waitUntilGone("browser-empty")
        let opened = try await layout(of: session)
        let browserRegion = try XCTUnwrap(LayoutRegion.allCases.first { region in
            opened.surfaces(in: region).contains { if case .browser = $0 { true } else { false } }
        })
        XCTAssertEqual(browserRegion, .side, "a new browser tab opens in the side")
        let panel = element("side-region")
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        drag(tabTitle("diff"), to: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
        let layout = try await waitForLayout("Diff moved into the side", of: session) { $0.side.contains(.diff) }
        XCTAssertFalse(layout.main.contains(.diff))
    }

    /// A drop outside every zone (the sidebar) is a cancel: nothing moves, no overlay stays.
    func testADropOutsideTheWorkspaceMovesNothing() async throws {
        let session = try await launchWithDiff()
        let before = try await layout(of: session)
        drag(tabTitle("diff"), to: center(projectHeader()))
        assertNoOverlay("after a drag ended outside")
        try await Task.sleep(for: .seconds(1))
        let after = try await layout(of: session)
        XCTAssertEqual(after.main, before.main)
        XCTAssertEqual(after.side, before.side)
        XCTAssertEqual(after.bottom, before.bottom)
    }

    // MARK: Context menu

    private static let moveTitles: [LayoutRegion: String] = [.main: "Move to Main", .bottom: "Move to Bottom", .side: "Move to Side"]

    /// Right-clicks the tab's title (by coordinate: no hittability check inside the tab bar's scroll view).
    private func openMenu(_ title: XCUIElement) {
        center(title).rightClick()
    }

    /// The open context menu's Move item: by its id, else by its title (a context menu item may not carry the id).
    private func moveItem(_ region: LayoutRegion) -> XCUIElement {
        let byID = element("tab-move-\(region.rawValue)")
        return byID.exists ? byID : app.menuItems[Self.moveTitles[region]!]
    }

    /// Picks Move to `region` from the tab's context menu.
    private func moveByMenu(_ title: XCUIElement, to region: LayoutRegion) {
        openMenu(title)
        let item = moveItem(region)
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the tab's menu has no \(Self.moveTitles[region]!)")
        item.click()
    }

    /// The tab inside `container` (its tab bar), selected.
    private func assertSelectedTab(_ id: String, in container: String) {
        let tab = element(container).descendants(matching: .any).matching(identifier: id).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "\(id) not in \(container)")
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: tab)
        XCTAssertEqual(XCTWaiter().wait(for: [selected], timeout: 5), .completed, "\(id) not selected in \(container)")
    }

    /// Move to Side from a main tab's menu: the collapsed side opens with the tab selected there; main no longer has it.
    /// The menu offers the other two regions only.
    func testTheContextMenuMovesATabToTheSide() async throws {
        let session = try await launchWithDiff()
        XCTAssertFalse(element("side-region").exists)
        openMenu(tabTitle("diff"))
        XCTAssertTrue(moveItem(.side).waitForExistence(timeout: 5))
        XCTAssertTrue(moveItem(.bottom).exists)
        XCTAssertFalse(moveItem(.main).exists, "a main tab's menu offers Move to Main")
        moveItem(.side).click()
        let layout = try await waitForLayout("Diff moved to the opened side", of: session) { $0.side.contains(.diff) && !$0.sideCollapsed }
        XCTAssertFalse(layout.main.contains(.diff))
        XCTAssertTrue(element("side-region").waitForExistence(timeout: 10))
        assertSelectedTab("tab-diff", in: "side-region")
    }

    /// Move to Bottom opens the collapsed bottom with the tab selected there.
    func testTheContextMenuMovesATabToTheBottom() async throws {
        let session = try await launchWithDiff()
        moveByMenu(tabTitle("diff"), to: .bottom)
        let layout = try await waitForLayout("Diff moved to the opened bottom", of: session) { $0.bottom.contains(.diff) && !$0.bottomCollapsed }
        XCTAssertFalse(layout.main.contains(.diff))
        XCTAssertTrue(element("bottom-region").waitForExistence(timeout: 10))
        assertSelectedTab("tab-diff", in: "bottom-region")
    }

    // MARK: Emptied regions collapse

    /// Dragging the side's only tab to main's body moves it and closes the side region (one batch).
    func testDraggingTheLastSideTabToMainClosesTheSide() async throws {
        let session = try await launchWithDiff(extra: [.openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)])
        XCTAssertTrue(element("side-region").waitForExistence(timeout: 10))
        // Below the main tab bar's Diff tab, inside the main column: the `workspace` element's frame is wider than the
        // workspace row (a normalized x of 0.25 lands left of it, so the drop left the window's workspace: #887).
        drag(tabTitle("files"), to: tabTitle("diff").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 200)))
        let layout = try await waitForLayout("Files moved to main, side closed", of: session) {
            $0.main.contains(.files) && $0.side.isEmpty && $0.sideCollapsed
        }
        XCTAssertFalse(layout.side.contains(.files))
        waitUntilGone("side-region", timeout: 10)
        XCTAssertFalse(element("side-region").exists, "the emptied side stayed open")
    }

    /// Move to Main from the bottom's only tab's menu closes the bottom region.
    func testMovingTheLastBottomTabByTheMenuClosesTheBottom() async throws {
        let session = try await launchWithDiff(extra: [.openTab(.files, in: .bottom, at: nil), .setCollapsed(.bottom, false)])
        XCTAssertTrue(element("bottom-region").waitForExistence(timeout: 10))
        moveByMenu(tabTitle("files"), to: .main)
        try await waitForLayout("Files moved to main, bottom closed", of: session) {
            $0.main.contains(.files) && $0.bottom.isEmpty && $0.bottomCollapsed
        }
        waitUntilGone("bottom-region", timeout: 10)
        XCTAssertFalse(element("bottom-region").exists, "the emptied bottom stayed open")
    }

    /// Closing the side's only tab with its close button closes the side region.
    func testClosingTheLastSideTabClosesTheSide() async throws {
        let session = try await launchWithDiff(extra: [.openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)])
        XCTAssertTrue(element("side-region").waitForExistence(timeout: 10))
        // Only the focused region's selected tab has the close button without ⌘.
        element("tab-files").click()
        let close = element("tab-close-files")
        if close.waitForExistence(timeout: 5) {
            element("tab-close-files").click()
        } else {
            // Same `close` action from the tab's menu.
            openMenu(tabTitle("files"))
            let item = app.menuItems["Close Tab"].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "Files has no close button nor Close Tab")
            item.click()
        }
        try await waitForLayout("Files closed, side closed", of: session) { $0.side.isEmpty && $0.sideCollapsed && !$0.main.contains(.files) }
        waitUntilGone("side-region", timeout: 10)
        XCTAssertFalse(element("side-region").exists, "the emptied side stayed open")
    }

    /// A terminal moved by the menu keeps its shell: the scrollback is there and typing still reaches it.
    func testAMovedTerminalStaysLive() async throws {
        let session = try await launchWithDiff()
        app.typeKey("t", modifierFlags: .command)
        let terminalTab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-terminal:'")).firstMatch
        XCTAssertTrue(terminalTab.waitForExistence(timeout: 30))
        let surface = element("terminal-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 30))
        // The harness shell prints READY, then echoes input (`exec cat`).
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'READY'"), object: surface)
        XCTAssertEqual(XCTWaiter().wait(for: [ready], timeout: 20), .completed)
        let opened = try await layout(of: session)
        let terminal = try XCTUnwrap(opened.bottom.first { if case .terminal = $0 { true } else { false } }, "⌘T opens in the bottom")

        let title = terminalTab.staticTexts.firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        moveByMenu(title, to: .side)
        try await waitForLayout("the terminal moved to the side", of: session) { $0.side.contains(terminal) && !$0.bottom.contains(terminal) }
        assertSelectedTab("tab-\(terminal.id)", in: "side-region")

        let moved = element("side-region").descendants(matching: .any).matching(identifier: "terminal-surface").firstMatch
        XCTAssertTrue(moved.waitForExistence(timeout: 10))
        let kept = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'READY'"), object: moved)
        XCTAssertEqual(XCTWaiter().wait(for: [kept], timeout: 10), .completed, "the moved terminal lost its scrollback")
        moved.click()
        app.typeText("moved-ping\n")
        let echoed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'moved-ping'"), object: moved)
        XCTAssertEqual(XCTWaiter().wait(for: [echoed], timeout: 20), .completed, "the moved terminal doesn't take typing")
    }

    /// A browser tab moved by the menu keeps its loaded page (the daemon's tab: no empty state, same URL).
    func testAMovedBrowserTabKeepsItsPage() async throws {
        try requireEmbeddedBrowserHost()
        let server = try FixtureHTTPServer(html: "<!doctype html><html><head><title>Move Fixture</title></head><body><p>Fixture body</p></body></html>")
        try await server.start()
        addTeardownBlock { server.stop() }
        let session = try await launchWithDiff()
        addTab("browser")
        let field = element("browser-url-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText(server.url + "\r")
        let browserTab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-browser:'")).firstMatch
        XCTAssertTrue(browserTab.waitForExistence(timeout: 10))
        XCTAssertTrue(browserTab.staticTexts["Move Fixture"].waitForExistence(timeout: 20), "the page didn't load")
        waitUntilGone("browser-empty")
        let opened = try await layout(of: session)
        let browser = try XCTUnwrap(opened.side.first { if case .browser = $0 { true } else { false } }, "a new browser tab opens in the side")

        moveByMenu(browserTab.staticTexts["Move Fixture"], to: .main)
        try await waitForLayout("the browser tab moved to main", of: session) { $0.main.contains(browser) && !$0.side.contains(browser) }
        let movedTab = element("tab-\(browser.id)")
        XCTAssertTrue(movedTab.staticTexts["Move Fixture"].waitForExistence(timeout: 10))
        XCTAssertFalse(element("side-region").descendants(matching: .any).matching(identifier: "tab-\(browser.id)").firstMatch.exists)
        let movedField = element("browser-url-field")
        XCTAssertTrue(movedField.waitForExistence(timeout: 10))
        XCTAssertFalse(element("browser-empty").exists, "the moved tab shows the empty state")
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "127.0.0.1"), object: movedField)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 10), .completed, "the moved tab lost its URL")
    }
}
