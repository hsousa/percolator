import PercolatorClient
import PercolatorProtocol
import XCTest

/// Panel tabs (#1419, ADR 0050): a host panel's list draws with its title and badge on the tab, a row shows its detail,
/// a row action reaches the daemon (refused until the verbs land, #1424: the notice says so), a folder change redraws,
/// a failed run keeps the tree under a banner, and a removed panel offers Remove.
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
        #"{"panelAPI":1,"title":"Pull requests","symbol":"arrow.triangle.pull","run":\#(run)}"#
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
}
