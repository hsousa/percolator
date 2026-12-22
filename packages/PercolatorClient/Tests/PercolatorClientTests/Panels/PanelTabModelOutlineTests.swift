import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Nested list rows in `PanelTabModel` (#1436): nested rows select, prune and load details like top ones; a row's
/// collapsed state starts from the tree and is this client's after that; collapsing moves a hidden selection up.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabModelOutlineTests {
    typealias Base = PanelTabModelTests

    /// run (collapsed) > job > step (lazy detail), job2; leaf `other` (a stray `collapsed`).
    static func outlineTree(stepTitle: String = "Step", collapsedRun: Bool = true) throws -> PanelTree {
        try Base.tree(#"""
        {"panelAPI":1,"body":{"kind":"list","selection":"multi","sections":[{"id":"s","rows":[
          {"id":"run","title":"Run","collapsed":\#(collapsedRun),"children":[
            {"id":"job","title":"Job","children":[{"id":"step","title":"\#(stepTitle)","lazyDetail":true}]},
            {"id":"job2","title":"Job 2"}]},
          {"id":"other","title":"Other","collapsed":true}]}]}}
        """#)
    }

    private func started(_ source: Base.FakeSource) async -> PanelTabModel {
        let model = PanelTabModel(key: Base.key, source: source, clock: ManualClock())
        model.start()
        await waitUntil { model.phase != .loading }
        return model
    }

    private func redraw(_ source: Base.FakeSource, _ model: PanelTabModel, _ tree: PanelTree, at seconds: TimeInterval) async {
        source.emit(Base.view(tree, at: seconds))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: seconds) }
    }

    @Test func aNestedRowIsFoundSelectedKeptAndAsksForItsDetail() async throws {
        let source = Base.FakeSource()
        source.answer = .success(Base.view(try Self.outlineTree(collapsedRun: false)))
        let model = await started(source)
        #expect(model.row("step")?.title == "Step")
        model.select(["step"])
        await waitUntil { source.acts.count == 1 }
        #expect(source.acts == [.detail(row: "step")])
        await redraw(source, model, try Self.outlineTree(stepTitle: "Step again", collapsedRun: false), at: 2)
        #expect(model.selection == ["step"])
        #expect(model.row("step")?.title == "Step again")
        await model.stop()
    }

    @Test func aRowsCollapsedStartsFromTheTreeAndTheClientsChoiceSurvivesRedraws() async throws {
        let source = Base.FakeSource()
        source.answer = .success(Base.view(try Self.outlineTree()))
        let model = await started(source)
        let run = try #require(model.row("run"))
        let job = try #require(model.row("job"))
        let other = try #require(model.row("other"))
        #expect(model.isCollapsed(run) && !model.isCollapsed(job))
        #expect(!model.isCollapsed(other), "a row without children is never collapsed")
        model.toggleCollapsed(run)
        model.toggleCollapsed(job)
        await redraw(source, model, try Self.outlineTree(), at: 2)
        #expect(try !model.isCollapsed(#require(model.row("run"))))
        #expect(try model.isCollapsed(#require(model.row("job"))))
        await model.stop()
    }

    @Test func collapsingARowMovesASelectedDescendantUpToIt() async throws {
        let source = Base.FakeSource()
        source.answer = .success(Base.view(try Self.outlineTree(collapsedRun: false)))
        let model = await started(source)
        model.select(["job2"])
        model.toggleCollapsed(try #require(model.row("job")))
        #expect(model.selection == ["job2"], "a selection outside the collapsed row stays")
        model.toggleCollapsed(try #require(model.row("job")))
        model.select(["step", "other"])
        model.toggleCollapsed(try #require(model.row("run")))
        #expect(model.selection == ["run", "other"])
        model.toggleCollapsed(try #require(model.row("run")))
        #expect(model.selection == ["run", "other"], "expanding selects nothing new")
        await model.stop()
    }

    @Test func collapsingADisabledRowDropsItsHiddenSelectionInsteadOfSelectingIt() async throws {
        let source = Base.FakeSource()
        source.answer = .success(Base.view(try Base.tree(#"""
            {"panelAPI":1,"body":{"kind":"list","selection":"multi","sections":[{"id":"s","rows":[
              {"id":"run","title":"Run","disabled":true,"children":[{"id":"job","title":"Job"}]},
              {"id":"other","title":"Other"}]}]}}
            """#)))
        let model = await started(source)
        model.select(["job", "other"])
        model.toggleCollapsed(try #require(model.row("run")))
        #expect(model.selection == ["other"])
        await model.stop()
    }

    /// A redraw that hides a selected row (a new collapsed parent) moves the selection up to the nearest drawn row, as
    /// collapsing by hand does; a disabled one isn't selected.
    @Test func aRedrawThatHidesASelectedRowMovesTheSelectionUp() async throws {
        let source = Base.FakeSource()
        source.answer = .success(Base.view(try Self.outlineTree(collapsedRun: false)))
        let model = await started(source)
        model.select(["step", "other"])
        await redraw(source, model, try Self.outlineTree(collapsedRun: true), at: 2)
        #expect(model.selection == ["run", "other"])
        model.select(["step"])
        await redraw(source, model, try Base.tree(#"""
            {"panelAPI":1,"body":{"kind":"list","sections":[{"id":"s","rows":[
              {"id":"run","title":"Run","disabled":true,"collapsed":true,"children":[{"id":"step","title":"Step"}]}]}]}}
            """#), at: 3)
        #expect(model.selection.isEmpty)
        await model.stop()
    }

    @Test func setCollapsedDoesNothingToALeafOrARowAlreadyThere() async throws {
        let source = Base.FakeSource()
        source.answer = .success(Base.view(try Self.outlineTree(collapsedRun: false)))
        let model = await started(source)
        let run = try #require(model.row("run"))
        model.setCollapsed(run, false)
        #expect(!model.isCollapsed(run))
        model.setCollapsed(run, true)
        #expect(model.isCollapsed(run))
        let other = try #require(model.row("other"))
        model.setCollapsed(other, true)
        #expect(!model.isCollapsed(other))
        await model.stop()
    }
}
