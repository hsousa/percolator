import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore
@testable import PercolatorMCPKit

/// Tables in the daemon (#1567): the columns kept with a tab, what a table's tree may not repeat, and its cells' actions.
@Suite(.timeLimit(.minutes(1))) struct PanelTableTests {
    static func body(columns: String = #"[{"id":"title","title":"Issue","sortable":true},{"id":"s","title":"Status","width":"small","hidden":true}]"#, id: String = "t") -> String {
        #"{"kind":"table","id":"\#(id)","columns":\#(columns),"sort":[{"column":"s","descending":true}],"sections":[{"id":"a","rows":["#
            + #"{"id":"r1","title":"One","cells":{"s":{"value":{"kind":"text","value":"Todo"},"badges":[{"text":"New"}],"action":{"title":"Go","action":{"verb":"copy","text":"one"}}}},"#
            + #""children":[{"id":"r3","title":"Three","cells":{"s":{"action":{"title":"Child","action":{"verb":"copy","text":"three"}}}}}]},"#
            + #"{"id":"r2","title":"Two","disabled":true,"cells":{"s":{"action":{"title":"No","action":{"verb":"copy","text":"two"}}}}}]}]}"#
    }

    private func tree(_ body: String, toolbar: String = "[]") throws -> PanelTree {
        let output = Data(#"{"panelAPI":1,"toolbar":\#(toolbar),"body":\#(body)}"#.utf8)
        return try PanelRunner.tree(from: output, manifest: PanelManifest.parse(Data(PanelFake.manifest.utf8)), stderr: nil)
    }

    private func problem(_ body: String, toolbar: String = "[]") -> String? {
        do { _ = try tree(body, toolbar: toolbar); return nil } catch { return (error as? PanelRunFailure)?.message ?? "\(error)" }
    }

    @Test func aTablesMistakesAreNamed() {
        #expect(problem(Self.body()) == nil)
        #expect(problem(Self.body(columns: #"[{"id":"s","title":"A"},{"id":"s","title":"B"}]"#)) == #"The table has two columns with id "s""#)
        let search = #"{"kind":"search","id":"t"}"#
        #expect(problem(Self.body(), toolbar: "[\(search)]") == #"The table and a toolbar control both have the id "t""#)
        let toggle = #"[{"kind":"menu","id":"m","title":"M","items":[{"kind":"toggle","id":"t","title":"T"}]}]"#
        #expect(problem(Self.body(), toolbar: toggle) == #"The table and a toolbar control both have the id "t""#)
        #expect(problem(Self.body(id: "m"), toolbar: toggle) == nil, "a menu has no value of its own")
        let odd = Self.body().replacingOccurrences(of: #"{"kind":"text","value":"Todo"}"#, with: #"{"kind":"spark"}"#)
        #expect(problem(odd) == #"The view tree has a accessory "spark" panelAPI 1 doesn't define"#)
        let twice = Self.body().replacingOccurrences(of: #""id":"r3""#, with: #""id":"r1""#)
        #expect(problem(twice) == #"The view tree has two rows with id "r1""#)
    }

    @Test func onlyACellsOwnActionOnAnEnabledRowIsAClick() throws {
        let tree = try tree(Self.body())
        func carries(_ text: String) -> Bool {
            PanelTreeCheck.carries(.action(PanelVerb(verb: "copy", arguments: ["text": .string(text)]), rows: nil), in: tree)
        }
        #expect(carries("one") && carries("three"))
        #expect(!carries("two"), "a disabled row's")
        #expect(!carries("made up"))
        let list = try self.tree(Self.body().replacingOccurrences(of: #""kind":"table""#, with: #""kind":"list""#))
        #expect(!PanelTreeCheck.carries(.action(PanelVerb(verb: "copy", arguments: ["text": .string("one")]), rows: nil), in: list), "a list draws no cells")
    }

    @Test func aCellRunsThroughTheHandlerAndAStaleOneDoesNot() async throws {
        let (rig, tab) = try await PanelActTests.opened(#"{"panelAPI":1,"body":\#(Self.body())}"#)
        func click(_ text: String) async -> Response {
            await rig.handler.handle(.panelAct(PanelActParams(
                sessionID: rig.session.id, tabID: tab.id,
                input: .action(PanelVerb(verb: "copy", arguments: ["text": .string(text)]), rows: ["r1"]), key: "panel-cell-r1-s")))
        }
        guard case .panelActed(let acted) = await click("one") else { Issue.record("not run"); return }
        #expect(acted.effect == .copy("one"))
        guard case .failure(let error) = await click("gone") else { Issue.record("ran"); return }
        #expect(error.code == .panelActionGone)
    }

    @Test func theOutlineNamesColumnsAndCells() throws {
        #expect(PanelOutline.lines(try tree(Self.body())) == [
            "panelAPI 1", #"table "t" sorted by "s" descending"#, #"  column "title" "Issue" sortable"#, #"  column "s" "Status" small hidden"#,
            #"  section "a""#, #"    row "r1" "One""#, #"      cell "s" "Todo" ["New"]"#, #"        action "Go" -> copy {"text":"one"}"#,
            #"      row "r3" "Three""#, #"        cell "s""#, #"          action "Child" -> copy {"text":"three"}"#,
            #"    row "r2" "Two" disabled"#, #"      cell "s""#, #"        action "No" -> copy {"text":"two"}"#,
        ])
    }

    // MARK: - Columns kept with the tab

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    private func set(_ rig: PanelTabRequestTests.Rig, _ tab: PanelTabID, _ table: String, _ columns: PanelTableColumns?) async -> Response {
        await rig.handler.handle(.panelSetColumns(PanelSetColumnsParams(sessionID: rig.session.id, tabID: tab, table: table, columns: columns)))
    }

    private func open(_ rig: PanelTabRequestTests.Rig) async throws -> PanelTab {
        guard case .panelTab(let tab) = await rig.open("prs") else { throw CancellationError() }
        return tab
    }

    @Test func columnsAreKeptPerTableApartFromTheStateAndSurviveARestart() async throws {
        let rig = try await PanelTabRequestTests.Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await open(rig)
        let a = PanelTableColumns(widths: ["s": 120], order: ["s", "p"]), b = PanelTableColumns(hidden: ["p": true])
        #expect(await set(rig, tab.id, "a", a) == .accepted)
        #expect(await set(rig, tab.id, "b", b) == .accepted)
        #expect(await rig.setState(["a": .array([])], of: tab.id) == .accepted)
        #expect(try await rig.stored().panelTabs?.first?.tables == ["a": a, "b": b])
        await rig.f.store.flush()
        let reloaded = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.session(rig.session.id)?.panelTabs?.first?.tables == ["a": a, "b": b])

        #expect(await set(rig, tab.id, "a", nil) == .accepted)
        #expect(await set(rig, tab.id, "b", PanelTableColumns(widths: [:])) == .accepted)
        #expect(try await rig.stored().panelTabs?.first?.tables == nil, "as the program declares them")
        #expect(try await rig.stored().panelTabs?.first?.state == ["a": .array([])])
    }

    @Test func badColumnsTabsAndSessionsAreRefusedAndNothingChanges() async throws {
        let rig = try await PanelTabRequestTests.Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await open(rig)
        let kept = PanelTableColumns(order: ["a"])
        _ = await set(rig, tab.id, "a", kept)
        let huge = PanelTableColumns(order: [String(repeating: "x", count: PanelTab.maxJSONBytes)])
        #expect(code(await set(rig, tab.id, "b", huge)) == .invalidRequest)
        #expect(code(await set(rig, tab.id, "", kept)) == .invalidRequest)
        #expect(code(await set(rig, PanelTabID(host: ManagerFixture.host, local: "nope"), "a", kept)) == .notFound)
        let elsewhere = PanelSetColumnsParams(sessionID: rig.other.id, tabID: tab.id, table: "a", columns: nil)
        #expect(code(await rig.handler.handle(.panelSetColumns(elsewhere))) == .notFound)
        let ghost = PanelSetColumnsParams(sessionID: SessionID(host: ManagerFixture.host, local: "nope"), tabID: tab.id, table: "a", columns: nil)
        #expect(code(await rig.handler.handle(.panelSetColumns(ghost))) == .notFound)
        #expect(try await rig.stored().panelTabs?.first?.tables == ["a": kept])
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
        #expect(code(await set(rig, tab.id, "a", nil)) == .invalidRequest)
    }

    @Test func closingTheTabDropsItsColumns() async throws {
        let rig = try await PanelTabRequestTests.Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await open(rig)
        _ = await set(rig, tab.id, "a", PanelTableColumns(order: ["a"]))
        _ = await rig.layout(.closeTab(.panel(tab.id)))
        #expect(code(await set(rig, tab.id, "a", nil)) == .notFound)
        #expect(try await open(rig).tables == nil)
    }

    /// Changing columns never runs the program; a sort does, and reaches it.
    @Test func columnsNeverRerunTheProgramAndASortDoes() async throws {
        let (rig, tab) = try await PanelActTests.opened(#"{"panelAPI":1,"body":\#(Self.body())}"#)
        let before = try await rig.view(tab) { $0.tree != nil && !$0.running }
        let params = PanelSetColumnsParams(sessionID: rig.session.id, tabID: tab.id, table: "t", columns: PanelTableColumns(widths: ["s": 80]))
        #expect(await rig.handler.handle(.panelSetColumns(params)) == .accepted)
        let after = try await rig.view(tab) { !$0.running }
        #expect(after.updatedAt == before.updatedAt)
        let sort = PanelTableSort.value(of: [PanelTableSort(column: "s")])
        _ = await rig.handler.handle(.panelSetState(PanelSetStateParams(sessionID: rig.session.id, tabID: tab.id, state: ["t": sort])))
        _ = try await rig.view(tab) { $0.updatedAt != before.updatedAt && !$0.running }
    }
}
