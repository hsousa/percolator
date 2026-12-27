import PercolatorClient
import PercolatorProtocol
import AppKit
import XCTest

/// Sidebar order, custom groups and project names (#304): default creation order, New Group from a project's menu,
/// drags into and out of a group, Delete Group, a daemon restart, renaming in Edit Project, the sort menu and a session reorder.
/// The layout lives in the daemon, so each step is checked there too (`TestDaemon.sidebar()`).
final class SidebarGroupsUITests: PercolatorUITestCase {
    private let names = ["zeta", "alpha", "mid"]

    /// zeta, alpha, mid, added in that order (not name order).
    @discardableResult
    private func seedThree() async throws -> [String: Project] {
        var projects: [String: Project] = [:]
        for name in names { projects[name] = try await daemon.seed(projectName: name).project }
        return projects
    }

    /// The screen x of the leftmost dark pixel across `frame`'s middle row in `screenshot` (of a window at `window`):
    /// where a glyph is drawn, which an element's AX frame doesn't say.
    private func inkMinX(in frame: CGRect, screenshot: XCUIScreenshot, window: CGRect) -> CGFloat? {
        guard let image = screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let scale = CGFloat(width) / window.width
        // The context's rows run top-down in memory, as the screenshot's.
        let row = Int(((frame.midY - window.minY) * scale).rounded())
        let first = max(0, Int(((frame.minX - window.minX) * scale).rounded()))
        let last = min(width, Int(((frame.maxX - window.minX) * scale).rounded()))
        guard (0..<height).contains(row), first < last else { return nil }
        for x in first..<last {
            let offset = (row * width + x) * 4
            let luminance = (Int(pixels[offset]) + Int(pixels[offset + 1]) + Int(pixels[offset + 2])) / 3
            if luminance < 180 { return window.minX + CGFloat(x) / scale }
        }
        return nil
    }

    private func waitForHeaders(_ names: [String]) {
        for name in names {
            XCTAssertTrue(element("project-header-\(name)").waitForExistence(timeout: 20), "no header for \(name)")
        }
    }

    /// The project names in the order the sidebar lists them (top to bottom).
    private func projectOrder(_ names: [String]) -> [String] {
        names
            .map { (name: $0, y: element("project-header-\($0)").frame.minY) }
            .sorted { $0.y < $1.y }
            .map(\.name)
    }

    private func waitForOrder(_ expected: [String], file: StaticString = #filePath, line: UInt = #line) {
        let matches = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.projectOrder(expected) == expected }, object: nil
        )
        _ = XCTWaiter().wait(for: [matches], timeout: 10)
        XCTAssertEqual(projectOrder(expected), expected, file: file, line: line)
    }

    /// Waits until the daemon's layout satisfies `check`.
    private func waitForLayout(_ what: String, _ check: @escaping (SidebarLayout) -> Bool) async throws {
        _ = try await daemon.poll(what, timeout: .seconds(10)) { () async throws -> SidebarLayout? in
            let layout = try await self.daemon.sidebar()
            return check(layout) ? layout : nil
        }
    }

    private static func group(named name: String, in layout: SidebarLayout) -> SidebarGroup? {
        layout.entries.lazy.compactMap { entry -> SidebarGroup? in
            if case .group(let group) = entry, group.name == name { group } else { nil }
        }.first
    }

    private static func isTopLevel(_ project: ProjectID, in layout: SidebarLayout) -> Bool {
        layout.entries.contains(.project(project))
    }

    /// Opens a context-menu item: right-clicks `target` and clicks the item with id `item`.
    private func contextMenu(on target: XCUIElement, item: String) {
        XCTAssertTrue(target.waitForExistence(timeout: 20), "no \(target)")
        target.rightClick()
        let entry = element(item)
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "no \(item) in the menu")
        entry.click()
    }

    /// Opens a submenu item: right-clicks `target`, hovers the submenu with id `submenu`, clicks its item titled `title`.
    /// Items inside a submenu carry no accessibility id on macOS 27 (they read `menuAction:`), so they go by title.
    private func contextMenu(on target: XCUIElement, submenu: String, title: String) {
        XCTAssertTrue(target.waitForExistence(timeout: 20), "no \(target)")
        target.rightClick()
        let parent = element(submenu)
        XCTAssertTrue(parent.waitForExistence(timeout: 5), "no \(submenu) in the menu")
        parent.hover()
        let entry = parent.menuItems[title]
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "no \(title) in \(submenu)")
        entry.click()
    }

    /// Clicks the sort menu's `occurrence`-th item titled `title` (Projects' items come first: "Manual" 0 = Projects,
    /// 1 = Sessions): its Toggles carry no accessibility id (they read `menuAction:`).
    private func chooseSort(_ title: String, occurrence: Int = 0) {
        let menu = element("sidebar-sort-menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "no sidebar-sort-menu")
        menu.click()
        let entry = menu.menuItems.matching(NSPredicate(format: "title == %@", title)).element(boundBy: occurrence)
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "no \(title) in the sort menu")
        entry.click()
    }

    /// Names a new group in the New Group sheet and creates it.
    private func createGroupInSheet(_ name: String) {
        let field = element("group-name-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no New Group sheet")
        field.click()
        field.typeText(name)
        let create = element("group-name-create")
        XCTAssertTrue(create.isEnabled, "Create disabled for \(name)")
        create.click()
        waitUntilGone("group-name-field")
    }

    /// Drags `source` and drops it at `target` (`click(forDuration:…)`: the press form starts no SwiftUI drag on macOS;
    /// see `apps/mac/AGENTS.md` UI test harness). Slow, with a hold over the target, so a header drop target sees the
    /// hover as a person's drag would.
    private func drag(_ source: XCUIElement, to target: XCUICoordinate) {
        source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .click(forDuration: 0.6, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.6)
    }

    private func center(_ element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    // MARK: Tests

    func testProjectsKeepCreationOrderByDefault() async throws {
        try await seedThree()
        launchApp()
        waitForHeaders(names)
        waitForOrder(["zeta", "alpha", "mid"])
        XCTAssertFalse(element("group-by-folder").exists, "the folder grouping toggle is gone (#304)")
    }

    func testNewGroupFromAProjectMenuMovesItIn() async throws {
        let projects = try await seedThree()
        launchApp()
        waitForHeaders(names)

        contextMenu(on: element("project-header-alpha"), submenu: "project-menu-move", title: "New Group…")
        createGroupInSheet("Work")

        let header = element("group-header-Work")
        XCTAssertTrue(header.waitForExistence(timeout: 10), "no group-header-Work")
        XCTAssertLessThan(header.frame.minY, element("project-header-alpha").frame.minY, "the header leads its project")
        let alpha = try XCTUnwrap(projects["alpha"]).id
        try await waitForLayout("alpha in Work") { Self.group(named: "Work", in: $0)?.projectIDs == [alpha] }

        // The same name again is refused inline, Create stays disabled.
        contextMenu(on: element("project-header-mid"), submenu: "project-menu-move", title: "New Group…")
        let field = element("group-name-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("work")
        XCTAssertTrue(element("group-name-problem").waitForExistence(timeout: 5), "no duplicate-name message")
        XCTAssertFalse(element("group-name-create").isEnabled)
        element("group-name-cancel").click()
        waitUntilGone("group-name-field")

        // Move to Group ▸ Work moves mid in too.
        contextMenu(on: element("project-header-mid"), submenu: "project-menu-move", title: "Work")
        let mid = try XCTUnwrap(projects["mid"]).id
        try await waitForLayout("mid in Work") { Self.group(named: "Work", in: $0)?.projectIDs == [alpha, mid] }
    }

    func testDraggingAProjectIntoAGroupAndBackOut() async throws {
        let projects = try await seedThree()
        let zeta = try XCTUnwrap(projects["zeta"]).id
        let mid = try XCTUnwrap(projects["mid"]).id
        try await daemon.createGroup("Work", containing: [mid])
        launchApp()
        waitForHeaders(names)
        let header = element("group-header-Work")
        XCTAssertTrue(header.waitForExistence(timeout: 20))

        // Onto the group header: appended to the group.
        drag(element("project-header-zeta"), to: center(header))
        try await waitForLayout("zeta in Work") { Self.group(named: "Work", in: $0)?.projectIDs == [mid, zeta] }

        // The daemon's layout leads the List: wait for the rows to settle, else the next press lands on whatever row
        // animates under zeta's old frame.
        waitForOrder(["alpha", "mid", "zeta"])

        // Between alpha and the group header (alpha's lower half; the header itself is a drop target that appends):
        // out to the top level, before the group.
        drag(element("project-header-zeta"), to: element("project-header-alpha").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        try await waitForLayout("zeta top level") { Self.isTopLevel(zeta, in: $0) && Self.group(named: "Work", in: $0)?.projectIDs == [mid] }
        waitForOrder(["alpha", "zeta", "mid"])
        XCTAssertLessThan(element("project-header-zeta").frame.minY, header.frame.minY, "zeta leads the group")
    }

    /// Loose projects and group members line up with a group header's glyph (#704: no member inset), and a group header
    /// right under another (empty or collapsed) one has no air above it, unlike one after a member.
    func testProjectsLineUpAndStackedGroupHeadersSitClose() async throws {
        let projects = try await seedThree()
        let mid = try XCTUnwrap(projects["mid"]).id
        try await daemon.createGroup("Work", containing: [mid])
        try await daemon.createGroup("Play", containing: [])
        try await daemon.createGroup("Side", containing: [])
        launchApp()
        waitForHeaders(names)
        let work = element("group-header-Work"), play = element("group-header-Play"), side = element("group-header-Side")
        XCTAssertTrue(side.waitForExistence(timeout: 20))
        waitForOrder(["zeta", "alpha", "mid"])

        let loose = element("project-tile-zeta").frame, member = element("project-tile-mid").frame
        let gapAfterMember = play.frame.minY - element("project-header-mid").frame.maxY
        let stackedGap = side.frame.minY - play.frame.maxY
        let window = app.windows.firstMatch
        let screenshot = window.screenshot()
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = "sidebar"
        shot.lifetime = .keepAlways
        add(shot)
        // The header's AX frame is its row's, not its glyph's: a leading padding inside the row doesn't move it (#589:
        // it once drew the glyph 10pt in, right of a member's tile), so the glyph is found in the screenshot.
        let glyph = try XCTUnwrap(inkMinX(in: work.frame, screenshot: screenshot, window: window.frame), "no group glyph drawn")
        let measured = "header \(work.frame.minX), glyph \(glyph), loose tile \(loose.minX), member tile \(member.minX), "
            + "gap after member \(gapAfterMember), stacked gap \(stackedGap)"
        print("sidebar insets: \(measured)")

        XCTAssertEqual(glyph, loose.minX, accuracy: 2, "the group glyph lines up with a loose project's tile: \(measured)")
        XCTAssertEqual(loose.minX, work.frame.minX, accuracy: 1.5, "a loose project's tile lines up with the group glyph: \(measured)")
        XCTAssertEqual(member.minX, loose.minX, accuracy: 1.5, "a member's tile lines up with a loose project's: \(measured)")
        XCTAssertLessThanOrEqual(stackedGap, 6, "stacked group headers sit ~4pt apart: \(measured)")
        XCTAssertGreaterThan(gapAfterMember, stackedGap + 3, "a header after a member keeps its air: \(measured)")
    }

    func testDeletingAGroupKeepsItsProjects() async throws {
        let projects = try await seedThree()
        let alpha = try XCTUnwrap(projects["alpha"]).id
        try await daemon.createGroup("Work", containing: [alpha])
        launchApp()
        waitForHeaders(names)

        contextMenu(on: element("group-header-Work"), item: "group-menu-delete")
        waitUntilGone("group-header-Work")
        waitForHeaders(names)
        try await waitForLayout("no groups, alpha top level") { layout in
            Self.group(named: "Work", in: layout) == nil && Self.isTopLevel(alpha, in: layout)
        }
        // Deleted in place: alpha stays where the group was (last: `createGroup` appended it).
        waitForOrder(["zeta", "mid", "alpha"])
    }

    func testOrderAndGroupsSurviveADaemonRestart() async throws {
        let projects = try await seedThree()
        let mid = try XCTUnwrap(projects["mid"]).id
        let zeta = try XCTUnwrap(projects["zeta"]).id
        try await daemon.applySidebar([.moveProject(mid, group: nil, index: 0)])
        try await daemon.createGroup("Work", containing: [zeta])
        launchApp()
        waitForHeaders(names)
        XCTAssertTrue(element("group-header-Work").waitForExistence(timeout: 20))
        waitForOrder(["mid", "alpha", "zeta"])

        app.terminate()
        daemon.kill()
        try await daemon.start()
        launchApp()
        waitForHeaders(names)
        XCTAssertTrue(element("group-header-Work").waitForExistence(timeout: 20), "the group came back")
        waitForOrder(["mid", "alpha", "zeta"])
        XCTAssertLessThan(element("group-header-Work").frame.minY, element("project-header-zeta").frame.minY)
    }

    func testRenameProjectChangesItsHeaderAndHome() async throws {
        try await seedThree()
        launchApp()
        waitForHeaders(names)

        contextMenu(on: element("project-header-alpha"), item: "project-menu-edit")
        let field = element("project-name-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no project editor")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        // Esc keeps the name.
        field.typeText("Half typed")
        field.typeKey(.escape, modifierFlags: [])
        waitUntilGone("project-name-field")
        XCTAssertTrue(element("project-header-alpha").exists, "Esc renamed the project")
        contextMenu(on: element("project-header-alpha"), item: "project-menu-edit")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no project editor")
        XCTAssertEqual(field.value as? String, "alpha")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Alpha App\r")

        XCTAssertTrue(element("project-header-Alpha App").waitForExistence(timeout: 10), "header not renamed")
        waitUntilGone("project-header-alpha")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("project-name-field")
        // #893: `project.rename` leaves the project's sessions' names alone.
        // Its workspace is named after it (#1635).
        let workspaces = try await daemon.projects().compactMap(\.workspaceSessionID)
        let sessions = try await daemon.sessions().filter { !workspaces.contains($0.id) }
        XCTAssertFalse(sessions.contains { $0.name == "Alpha App" }, "a session was renamed with the project")
        // Still in the same place.
        waitForOrder(["zeta", "Alpha App", "mid"])
    }

    func testSortMenuAlphabeticalThenManualRestoresTheOrder() async throws {
        try await seedThree()
        launchApp()
        waitForHeaders(names)
        waitForOrder(["zeta", "alpha", "mid"])

        chooseSort("Alphabetical")
        waitForOrder(["alpha", "mid", "zeta"])
        try await waitForLayout("alphabetical") { $0.projectSort == .alphabetical }

        chooseSort("Manual")
        waitForOrder(["zeta", "alpha", "mid"])
        try await waitForLayout("manual") { $0.projectSort == .manual }
    }

    func testDraggingASessionReordersItWithinItsProject() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["home", "one", "two"])
        launchApp()
        let one = element("session-row-one")
        let two = element("session-row-two")
        XCTAssertTrue(one.waitForExistence(timeout: 20))
        XCTAssertTrue(two.waitForExistence(timeout: 20))
        XCTAssertLessThan(one.frame.minY, two.frame.minY, "creation order first")

        // Two onto the top half of one: before it.
        drag(two, to: one.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        let ids = seed.sessions.dropFirst().map(\.id)
        try await waitForLayout("two before one") { ($0.sessionOrder[seed.project.id] ?? []).filter(ids.contains) == [ids[1], ids[0]] }
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in two.frame.minY < one.frame.minY }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [reordered], timeout: 10), .completed, "the rows did not swap")
    }

    /// A group's header (its name is a plain Button) starts a drag; dropped on a loose project's upper half, the group
    /// moves before it among the top-level entries, its members with it.
    func testDraggingAGroupMovesItAmongTopLevelEntries() async throws {
        let projects = try await seedThree()
        let mid = try XCTUnwrap(projects["mid"]).id
        let work = try await daemon.createGroup("Work", containing: [mid])
        launchApp()
        waitForHeaders(names)
        let header = element("group-header-Work")
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        waitForOrder(["zeta", "alpha", "mid"])

        drag(header, to: element("project-header-zeta").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
        try await waitForLayout("Work first") { layout in
            guard case .group(let group) = layout.entries.first else { return false }
            return group.id == work && group.projectIDs == [mid]
        }
        waitForOrder(["mid", "zeta", "alpha"])
        XCTAssertLessThan(header.frame.minY, element("project-header-mid").frame.minY, "the header leads its member")
    }

    /// A project dropped between two members of a group (the upper member's lower half) joins the group there.
    func testDroppingAProjectAmongAGroupsMembersJoinsItThere() async throws {
        let projects = try await seedThree()
        let zeta = try XCTUnwrap(projects["zeta"]).id
        let alpha = try XCTUnwrap(projects["alpha"]).id
        let mid = try XCTUnwrap(projects["mid"]).id
        try await daemon.createGroup("Work", containing: [alpha, mid])
        launchApp()
        waitForHeaders(names)
        XCTAssertTrue(element("group-header-Work").waitForExistence(timeout: 20))
        waitForOrder(["zeta", "alpha", "mid"])

        drag(element("project-header-zeta"), to: element("project-header-alpha").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        try await waitForLayout("zeta between alpha and mid") { Self.group(named: "Work", in: $0)?.projectIDs == [alpha, zeta, mid] }
        waitForOrder(["alpha", "zeta", "mid"])
    }

    func testRenameGroupRenamesItsHeader() async throws {
        let projects = try await seedThree()
        let alpha = try XCTUnwrap(projects["alpha"]).id
        try await daemon.createGroup("Work", containing: [alpha])
        launchApp()
        waitForHeaders(names)

        contextMenu(on: element("group-header-Work"), item: "group-menu-rename")
        let field = element("group-name-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no Rename Group sheet")
        XCTAssertEqual(field.value as? String, "Work", "the field starts with the group's name")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Play")
        element("group-name-create").click()
        waitUntilGone("group-name-field")

        XCTAssertTrue(element("group-header-Play").waitForExistence(timeout: 10), "header not renamed")
        waitUntilGone("group-header-Work")
        try await waitForLayout("Work renamed Play") { Self.group(named: "Play", in: $0)?.projectIDs == [alpha] }
    }

    /// The group header's "＋" menu: Add Project… adds the chosen folder and moves it to the group's end.
    func testAddProjectFromAGroupsPlusMenuPutsItInTheGroup() async throws {
        let demo = try await daemon.seed(projectName: "demo").project
        try daemon.makeRepository(named: "other")
        try await daemon.createGroup("Work", containing: [demo.id])
        launchApp()
        let header = element("group-header-Work")
        XCTAssertTrue(header.waitForExistence(timeout: 20))

        header.hover()
        let plus = element("group-add-Work")
        XCTAssertTrue(plus.waitForExistence(timeout: 5), "hovering the group header shows no ＋")
        plus.click()
        let add = element("group-menu-add-project")
        XCTAssertTrue(add.waitForExistence(timeout: 5), "no Add Project… in the ＋ menu")
        add.click()
        let row = element("palette-add-project-row-other")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the Add Project sheet didn't open in the projects' folder")
        row.click()
        let addButton = element("palette-add-project-add")
        let named = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'other'"), object: addButton)
        XCTAssertEqual(XCTWaiter().wait(for: [named], timeout: 5), .completed, "Add reads \(addButton.label)")
        addButton.click()
        waitUntilGone("palette-add-project-list")

        XCTAssertTrue(element("project-header-other").waitForExistence(timeout: 10), "the added project isn't in the sidebar")
        let projects = try await daemon.projects()
        let other = try XCTUnwrap(projects.first { $0.name == "other" }).id
        try await waitForLayout("other in Work") { Self.group(named: "Work", in: $0)?.projectIDs == [demo.id, other] }
    }

    /// Same from a collapsed group: the group opens so the new home isn't hidden.
    func testAddProjectFromACollapsedGroupsPlusMenuOpensTheGroup() async throws {
        let demo = try await daemon.seed(projectName: "demo").project
        try daemon.makeRepository(named: "other")
        try await daemon.createGroup("Work", containing: [demo.id])
        launchApp()
        let header = element("group-header-Work")
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        header.click()
        let collapsed = NSPredicate(format: "value == 'collapsed'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: collapsed, object: header)], timeout: 10), .completed, "the group didn't collapse")

        header.hover()
        let plus = element("group-add-Work")
        XCTAssertTrue(plus.waitForExistence(timeout: 5), "hovering the group header shows no ＋")
        plus.click()
        let add = element("group-menu-add-project")
        XCTAssertTrue(add.waitForExistence(timeout: 5), "no Add Project… in the ＋ menu")
        add.click()
        let row = element("palette-add-project-row-other")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the Add Project sheet didn't open in the projects' folder")
        row.click()
        let addButton = element("palette-add-project-add")
        let named = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'other'"), object: addButton)
        XCTAssertEqual(XCTWaiter().wait(for: [named], timeout: 5), .completed, "Add reads \(addButton.label)")
        addButton.click()
        waitUntilGone("palette-add-project-list")

        XCTAssertTrue(element("project-header-other").waitForExistence(timeout: 10), "the added project isn't in the sidebar")
        let projects = try await daemon.projects()
        let other = try XCTUnwrap(projects.first { $0.name == "other" }).id
        try await waitForLayout("other in Work") { Self.group(named: "Work", in: $0)?.projectIDs == [demo.id, other] }
    }

    /// The toolbar's Add menu > Group with no project: an empty group at the end.
    func testNewGroupFromTheAddMenuMakesAnEmptyGroup() async throws {
        try await seedThree()
        launchApp()
        waitForHeaders(names)

        let menu = element("sidebar-add-menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.click()
        let item = element("sidebar-add-group")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no Group in the Add menu")
        item.click()
        createGroupInSheet("Later")

        let header = element("group-header-Later")
        XCTAssertTrue(header.waitForExistence(timeout: 10), "no header for the empty group")
        try await waitForLayout("empty Later last") { layout in
            guard case .group(let group) = layout.entries.last else { return false }
            return group.name == "Later" && group.projectIDs.isEmpty
        }
        for name in names {
            XCTAssertLessThan(element("project-header-\(name)").frame.minY, header.frame.minY, "\(name) leads the new group")
        }
    }

    /// A collapsed group with a session waiting on approval shows the count on its header (not while hovered).
    func testACollapsedGroupShowsHowManySessionsWait() async throws {
        try installPermissionFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        try await daemon.createGroup("Work", containing: [seed.project.id])
        launchApp()
        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        let (client, _) = try await daemon.connect()
        try await client.prompt("make a file", to: seed.sessions[1].agents[0].id)
        await client.close()
        let allow = element("sidebar").descendants(matching: .any).matching(identifier: "approval-allow").firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 20), "the session never waited on approval")
        XCTAssertFalse(element("group-attention-Work").exists, "an expanded group shows no count")

        let header = element("group-header-Work")
        header.click()
        let collapsed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'collapsed'"), object: header)
        XCTAssertEqual(XCTWaiter().wait(for: [collapsed], timeout: 10), .completed, "the group didn't collapse")
        waitUntilGone("session-row-feature")
        // Off the header: a hovered header shows its ＋ instead of the count.
        element("sidebar-add-menu").hover()
        let badge = element("group-attention-Work")
        XCTAssertTrue(badge.waitForExistence(timeout: 10), "the collapsed group shows no waiting count")
        // A Text with an accessibility label reads it as its value here (macOS 27).
        XCTAssertEqual(badge.value as? String, "1 waiting")
    }

    /// A drop in a List scrolled down lands on the row under the pointer: `DropSession.location` is read in the List's
    /// visible space (the rows' window frames move with the scroll).
    func testADropInAScrolledSidebarLandsUnderThePointer() async throws {
        let many = (0..<26).map { String(format: "p%02d", $0) }
        var ids: [String: ProjectID] = [:]
        for name in many { ids[name] = try await daemon.seed(projectName: name).project.id }
        launchApp()
        let first = element("project-header-p00")
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        let sidebar = element("sidebar")
        let last = element("project-header-p25")
        let shown = { last.exists && last.isHittable && sidebar.frame.contains(CGPoint(x: last.frame.midX, y: last.frame.maxY)) }
        // Which sign scrolls down isn't documented for macOS: try one, then the other.
        for delta in [-400.0, 400.0] {
            for _ in 0..<6 where !shown() { sidebar.scroll(byDeltaX: 0, deltaY: delta) }
        }
        XCTAssertTrue(last.isHittable, "the last project never scrolled into view")
        XCTAssertFalse(first.isHittable && sidebar.frame.contains(CGPoint(x: first.frame.midX, y: first.frame.minY)), "the sidebar didn't scroll")

        // p25 onto p23's upper part: before p23.
        drag(last, to: element("project-header-p23").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
        let p22 = try XCTUnwrap(ids["p22"]), p23 = try XCTUnwrap(ids["p23"]), p25 = try XCTUnwrap(ids["p25"])
        try await waitForLayout("p25 before p23") { layout in
            let order = layout.entries.compactMap { if case .project(let id) = $0 { id } else { nil } }
            guard let at = order.firstIndex(of: p25), at > 0, at + 1 < order.count else { return false }
            return order[at - 1] == p22 && order[at + 1] == p23
        }
    }

    /// A project dragged onto a collapsed group's header: a short hover leaves it collapsed, one past
    /// `SidebarGroupHeader.springDelay` (0.8 s) springs it open; either way the project joins the group.
    func testHoveringACollapsedGroupDuringADragSpringsItOpen() async throws {
        let projects = try await seedThree()
        let zeta = try XCTUnwrap(projects["zeta"]).id
        let alpha = try XCTUnwrap(projects["alpha"]).id
        let mid = try XCTUnwrap(projects["mid"]).id
        try await daemon.createGroup("Work", containing: [mid])
        launchApp()
        waitForHeaders(names)
        let header = element("group-header-Work")
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        header.click()
        let collapsed = NSPredicate(format: "value == 'collapsed'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: collapsed, object: header)], timeout: 10), .completed)
        waitUntilGone("project-header-mid")

        element("project-header-zeta").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .click(forDuration: 0.6, thenDragTo: center(header), withVelocity: .fast, thenHoldForDuration: 0.2)
        try await waitForLayout("zeta in Work") { Self.group(named: "Work", in: $0)?.projectIDs == [mid, zeta] }
        waitUntilGone("project-header-zeta")
        XCTAssertEqual(header.value as? String, "collapsed", "a short hover opened the group")

        element("project-header-alpha").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .click(forDuration: 0.6, thenDragTo: center(header), withVelocity: .fast, thenHoldForDuration: 1.6)
        try await waitForLayout("alpha in Work") { Self.group(named: "Work", in: $0)?.projectIDs == [mid, zeta, alpha] }
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'expanded'"), object: header)
        XCTAssertEqual(XCTWaiter().wait(for: [expanded], timeout: 5), .completed, "the long hover didn't spring the group open")
    }
}
