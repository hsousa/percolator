import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `PanelTabModel`'s details (#1566): a card's as a row's, and a lazy one kept when a redraw leaves it out.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabModelDetailTests {
    typealias FakeSource = PanelTabModelTests.FakeSource

    static let lazy = #"{"id":"a","title":"A","lazyDetail":true}"#
    static func loaded(_ text: String, title: String = "A") -> String {
        #"{"id":"a","title":"\#(title)","lazyDetail":true,"detail":{"kind":"detail","text":"\#(text)"}}"#
    }

    private static func button() throws -> PanelAction {
        try PercolatorJSON.decoder().decode(PanelAction.self, from: Data(#"{"title":"Go","action":{"verb":"callback","id":"go"}}"#.utf8))
    }

    private func node(_ text: String) throws -> PanelTabModel.ShownDetail {
        .node(try PercolatorJSON.decoder().decode(PanelNode.self, from: Data(#"{"kind":"detail","text":"\#(text)"}"#.utf8)))
    }

    private func started(_ source: FakeSource, _ tree: PanelTree) async -> PanelTabModel {
        source.answer = .success(PanelTabModelTests.view(tree))
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: ManualClock())
        model.start()
        await waitUntil { model.phase != .loading }
        return model
    }

    private func draw(_ source: FakeSource, _ model: PanelTabModel, _ tree: PanelTree, at seconds: TimeInterval) async {
        source.emit(PanelTabModelTests.view(tree, at: seconds))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: seconds) }
    }

    /// A board whose lazy card `a` is selected and loaded (`text` "One"), at 2.
    private func loadedBoard(_ source: FakeSource) async throws -> PanelTabModel {
        let model = await started(source, try PanelTabModelBoardTests.boardTree(Self.lazy))
        model.select(["a"])
        await waitUntil { source.acts.count == 1 && !model.hasActInFlight }
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.loaded("One")), at: 2)
        #expect(try model.shownDetail(of: "a") == node("One"))
        return model
    }

    @Test func selectingALazyCardAsksOnceAndAFailureOffersRetry() async throws {
        let source = FakeSource()
        let model = await started(source, try PanelTabModelBoardTests.boardTree(Self.lazy + #",{"id":"b","title":"B"}"#))
        source.actResult = .failure(ProtocolError(code: .unsupported, message: "No network"))
        model.select(["a"])
        #expect(model.shownDetail(of: "a") == .loading)
        await waitUntil { model.shownDetail(of: "a") == .failed("No network") }
        model.select(["b"])
        #expect(model.shownDetail(of: "b") == nil, "a card without a detail shows none")
        model.select(["a"])
        #expect(source.acts == [.detail(row: "a")])

        source.actResult = .success(PanelActed())
        model.retryDetail(row: "a")
        #expect(model.shownDetail(of: "a") == .loading)
        await waitUntil { source.acts.count == 2 && !model.hasActInFlight }
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.loaded("Here")), at: 2)
        #expect(try model.shownDetail(of: "a") == node("Here"))
        await model.stop()
    }

    @Test func aTreeWithoutTheAskedDetailFailsIt() async throws {
        let source = FakeSource()
        let model = await started(source, try PanelTabModelBoardTests.boardTree(Self.lazy))
        model.select(["a"])
        await waitUntil { source.acts.count == 1 && !model.hasActInFlight }
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy), at: 2)
        #expect(model.shownDetail(of: "a") == .failed(PanelTabModel.missingDetailMessage))
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy), at: 3)
        #expect(source.acts.count == 1, "only Retry asks again after a failure")
        await model.stop()
    }

    @Test func aMovedCardKeepsItsSelectionAndDetailThroughASnapBack() async throws {
        let source = FakeSource()
        let model = await started(source, try PanelTabModelBoardTests.boardTree(#"{"id":"a","title":"A","detail":{"kind":"detail","text":"One"}}"#))
        model.select(["a"])
        source.holdsActs = true
        source.actResult = .failure(ProtocolError(code: .internalError, message: "boom"))
        #expect(model.moveCard("a", to: "doing"))
        #expect(model.selection == ["a"])
        #expect(try model.shownDetail(of: "a") == node("One"))
        await waitUntil { source.heldActs.count == 1 }
        source.resumeActs()
        await waitUntil { !model.isMoving(card: "a") }
        #expect(model.selection == ["a"])
        #expect(try model.shownDetail(of: "a") == node("One"))
        await model.stop()
    }

    /// The move's redraw leaves the loaded detail out: it stays shown while it is asked for again, once.
    @Test func aMovesRedrawWithoutTheLoadedDetailKeepsItAndAsksAgain() async throws {
        let source = FakeSource()
        let model = try await loadedBoard(source)
        #expect(model.moveCard("a", to: "doing"))
        await waitUntil { source.acts.count == 2 && !model.hasActInFlight }
        await draw(source, model, try PanelTabModelBoardTests.boardTree("", doing: Self.lazy), at: 3)
        #expect(model.selection == ["a"])
        #expect(try model.shownDetail(of: "a") == node("One"))
        await waitUntil { source.acts.count == 3 && !model.hasActInFlight }
        #expect(source.acts.last == .reloadDetail(row: "a"))
        #expect(try model.shownDetail(of: "a") == node("One"), "shown until the new one is here")
        await draw(source, model, try PanelTabModelBoardTests.boardTree("", doing: Self.loaded("Two")), at: 4)
        #expect(try model.shownDetail(of: "a") == node("Two"))
        #expect(source.acts.count == 3)
        await model.stop()
    }

    /// The same when the redraw overtakes the move's answer, as the daemon sends it.
    @Test func aRedrawBeforeTheMovesAnswerAsksAgainOnce() async throws {
        let source = FakeSource()
        let model = try await loadedBoard(source)
        source.holdsActs = true
        #expect(model.moveCard("a", to: "doing"))
        await waitUntil { source.heldActs.count == 1 }
        await draw(source, model, try PanelTabModelBoardTests.boardTree("", doing: Self.lazy), at: 3)
        #expect(try model.shownDetail(of: "a") == node("One"))
        await waitUntil { source.heldActs.count == 2 }
        #expect(source.acts.last == .reloadDetail(row: "a"))
        source.resumeActs()
        await waitUntil { !model.hasActInFlight }
        await draw(source, model, try PanelTabModelBoardTests.boardTree("", doing: Self.loaded("Two")), at: 4)
        #expect(try model.shownDetail(of: "a") == node("Two"))
        #expect(source.acts.count == 3)
        await model.stop()
    }

    /// A redraw (a refresh, a timer) without the loaded detail; the ask that fails says why, and stops asking.
    @Test func aReloadThatFailsSaysSoWithRetry() async throws {
        let source = FakeSource()
        let model = try await loadedBoard(source)
        source.actResult = .failure(ProtocolError(code: .internalError, message: "No network"))
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy), at: 3)
        await waitUntil { model.shownDetail(of: "a") == .failed("No network") }
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy), at: 4)
        #expect(source.acts.count == 2)
        await model.stop()
    }

    /// Two clients on one tab, each with its own card selected: a tree answering the other's never makes this one ask,
    /// else the two would redraw the tab for each other forever.
    @Test func anotherClientsDetailTreeKeepsThisOnesWithoutAsking() async throws {
        let source = FakeSource()
        let model = try await loadedBoard(source)
        let other = #"{"id":"b","title":"B","lazyDetail":true,"detail":{"kind":"detail","text":"Theirs"}}"#
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.loaded("One") + #",{"id":"b","title":"B","lazyDetail":true}"#), at: 3)
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy + "," + other), at: 4)
        #expect(try model.shownDetail(of: "a") == node("One"))
        #expect(source.acts.count == 1)

        // Its button isn't in the tree: the refused click loads the detail again.
        source.actResult = .failure(ProtocolError(code: .panelActionGone, message: "Gone"))
        source.holdsActs = true
        model.run(try Self.button(), id: "panel-action-detail-0@a", rows: ["a"])
        await waitUntil { source.heldActs.count == 1 }
        source.resumeActs()
        await waitUntil { source.heldActs.count == 1 }
        #expect(source.acts.last == .reloadDetail(row: "a"))
        #expect(source.acts.count == 3 && model.actionError == "Gone")
        source.actResult = .success(PanelActed())
        source.resumeActs()
        await waitUntil { !model.hasActInFlight }
        await model.stop()
    }

    /// A daemon before 234 would run the answer's `then`: a kept detail stays, and only the person's Retry asks (#1566).
    @Test func anOlderDaemonIsNeverAskedByItself() async throws {
        let source = FakeSource()
        source.reloadsPanelDetails = false
        let model = try await loadedBoard(source)
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy), at: 3)
        #expect(try model.shownDetail(of: "a") == node("One"))
        #expect(source.acts.count == 1)

        // A click its tree no longer carries: Retry, the person's, loads the detail again.
        source.actResult = .failure(ProtocolError(code: .panelActionGone, message: "Gone"))
        model.run(try Self.button(), id: "panel-action-detail-0@a", rows: ["a"])
        await waitUntil { !model.hasActInFlight }
        #expect(model.shownDetail(of: "a") == .failed(PanelTabModel.missingDetailMessage))
        source.actResult = .success(PanelActed())
        model.retryDetail(row: "a")
        await waitUntil { source.acts.count == 3 && !model.hasActInFlight }
        #expect(source.acts.last == .detail(row: "a"))
        await model.stop()
    }

    /// Nothing kept and a daemon that can't reload: Retry, never a spinner nothing ends.
    @Test func aDetailTurnedLazyOnAnOlderDaemonOffersRetry() async throws {
        let source = FakeSource()
        source.reloadsPanelDetails = false
        let model = await started(source, try PanelTabModelBoardTests.boardTree(#"{"id":"a","title":"A"}"#))
        model.select(["a"])
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy), at: 2)
        #expect(model.shownDetail(of: "a") == .failed(PanelTabModel.missingDetailMessage))
        #expect(source.acts.isEmpty)
        await model.stop()
    }

    /// The bundled My Issues prints a loaded detail without `lazyDetail`: it is kept all the same.
    @Test func aDetailPrintedWithoutTheLazyFlagIsKeptToo() async throws {
        let source = FakeSource()
        let model = await started(source, try PanelTabModelBoardTests.boardTree(Self.lazy))
        model.select(["a"])
        await waitUntil { source.acts.count == 1 && !model.hasActInFlight }
        await draw(source, model, try PanelTabModelBoardTests.boardTree(#"{"id":"a","title":"A","detail":{"kind":"detail","text":"One"}}"#), at: 2)
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy), at: 3)
        #expect(try model.shownDetail(of: "a") == node("One"))
        await waitUntil { source.acts.count == 2 }
        #expect(source.acts.last == .reloadDetail(row: "a"))
        await model.stop()
    }

    /// A program that prints every detail it has cached: another item's, there before, is no other client's answer.
    @Test func anotherItemsCachedDetailDoesntStopTheReload() async throws {
        let source = FakeSource()
        let cached = #"{"id":"b","title":"B","lazyDetail":true,"detail":{"kind":"detail","text":"Cached"}}"#
        let model = await started(source, try PanelTabModelBoardTests.boardTree(Self.loaded("One") + "," + cached))
        model.select(["a"])
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy + "," + cached), at: 2)
        #expect(try model.shownDetail(of: "a") == node("One"))
        await waitUntil { source.acts.count == 1 }
        #expect(source.acts == [.reloadDetail(row: "a")])
        await model.stop()
    }

    /// Another client's answer stays one through the end of a run that printed nothing new.
    @Test func aRunEndingOverAnotherClientsTreeDoesntAsk() async throws {
        let source = FakeSource()
        let lazyB = #"{"id":"b","title":"B","lazyDetail":true}"#
        let model = await started(source, try PanelTabModelBoardTests.boardTree(Self.loaded("One") + "," + lazyB))
        model.select(["a"])
        let theirs = try PanelTabModelBoardTests.boardTree(Self.lazy + #",{"id":"b","title":"B","detail":{"kind":"detail","text":"Theirs"}}"#)
        source.emit(PanelTabModelTests.view(theirs, at: 2, running: true))
        await waitUntil { model.view?.running == true }
        source.emit(PanelTabModelTests.view(theirs, at: 2))
        await waitUntil { model.view?.running == false }
        #expect(try model.shownDetail(of: "a") == node("One"))
        #expect(source.acts.isEmpty && !model.hasActInFlight)
        await model.stop()
    }

    @Test func aRemovedCardTakesItsDetailWithIt() async throws {
        let source = FakeSource()
        let model = try await loadedBoard(source)
        await draw(source, model, try PanelTabModelBoardTests.boardTree(), at: 3)
        #expect(model.selection == ["a"], "a is there, without a detail")
        #expect(model.shownDetail(of: "a") == nil, "no longer lazy: nothing kept")
        await draw(source, model, try PanelTabModelBoardTests.boardTree(#"{"id":"b","title":"B"}"#), at: 4)
        #expect(model.selection.isEmpty && model.shownDetail(of: "a") == nil)
        // Back again, it is a new card.
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy), at: 5)
        #expect(model.shownDetail(of: "a") == .loading)
        #expect(source.acts.count == 1)
        await model.stop()
    }

    /// Rows follow the same rule: a check's redraw without the loaded detail keeps it and asks again.
    @Test func aRowsDetailSurvivesItsOwnActsRedraw() async throws {
        let source = FakeSource()
        let model = await started(source, try PanelTabModelTests.listTree())
        model.select(["a"])
        await waitUntil { source.acts.count == 1 && !model.hasActInFlight }
        await draw(source, model, try PanelTabModelTests.listTree(lazyDetailOnA: #"{"kind":"detail","text":"One"}"#), at: 2)
        model.flipCheck(try #require(model.row("a")))
        await waitUntil { source.acts.count == 2 && !model.hasActInFlight }
        await draw(source, model, try PanelTabModelTests.listTree(), at: 3)
        #expect(try model.shownDetail(of: "a") == node("One"))
        await waitUntil { source.acts.count == 3 }
        #expect(source.acts.last == .reloadDetail(row: "a"))
        await model.stop()
    }

    /// Values typed into a card's form outlive a redraw as a row's do, also one that leaves the lazy form out.
    @Test func aCardsFormKeepsItsTypedValuesAcrossRedraws() async throws {
        let form = #"{"id":"a","title":"A","lazyDetail":true,"detail":{"kind":"form","id":"f","fields":[{"kind":"text","id":"t","label":"T"}],"submit":{"title":"Go","action":{"verb":"callback","id":"go"}}}}"#
        let source = FakeSource()
        let model = await started(source, try PanelTabModelBoardTests.boardTree(form))
        model.select(["a"])
        guard case .node(.form(let shown))? = model.shownDetail(of: "a") else { Issue.record("no form"); return }
        let input = try #require(PanelTabModel.inputs(of: shown).first)
        model.setFormValue(.string("typed"), for: input, in: shown)
        await draw(source, model, try PanelTabModelBoardTests.boardTree("", doing: form), at: 2)
        #expect(model.formValue(input, in: shown) == .string("typed"))
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy), at: 3)
        #expect(model.formValue(input, in: shown) == .string("typed"))
        await waitUntil { source.acts.count == 1 && !model.hasActInFlight }
        await draw(source, model, try PanelTabModelBoardTests.boardTree(form), at: 4)
        #expect(model.formValue(input, in: shown) == .string("typed"))
        // Another card selected: that form is gone, and what was typed in it.
        await draw(source, model, try PanelTabModelBoardTests.boardTree(#"{"id":"b","title":"B"}"#), at: 5)
        #expect(model.formValue(input, in: shown) == nil)
        await model.stop()
    }

    // MARK: Closing (#1660)

    private static let formRow = #"""
        {"id":"a","title":"A","detail":{"kind":"form","id":"reply","fields":[
          {"kind":"text","id":"t","label":"T","value":"old"},{"kind":"text","id":"e","label":"E"},{"kind":"toggle","id":"g","label":"G"}],
          "submit":{"title":"Send","action":{"verb":"callback","id":"send"}}}},
        {"id":"b","title":"B","detail":{"kind":"detail","text":"B"}}
        """#

    private func form(_ model: PanelTabModel) throws -> PanelForm {
        guard case .node(.form(let form))? = model.shownDetail(of: "a") else { throw ProtocolError(code: .notFound, message: "no form") }
        return form
    }

    @Test func closingAsksOnlyWhenAFormHoldsTypedValues() async throws {
        let model = await started(FakeSource(), try PanelTabModelBoardTests.boardTree(Self.formRow))
        model.select(["a"])
        let form = try form(model), inputs = PanelTabModel.inputs(of: form)
        #expect(model.detailClosing(of: "a") == .now)
        #expect(model.detailClosing(of: "b") == .now)
        model.setFormValue(.string("new"), for: inputs[0], in: form)
        #expect(model.detailClosing(of: "a") == .asks(form))
        #expect(model.detailClosing(of: "b") == .now)
        // Typed back to what the program sent, or emptied again: nothing to lose.
        model.setFormValue(.string("old"), for: inputs[0], in: form)
        model.setFormValue(.string(""), for: inputs[1], in: form)
        model.setFormValue(.bool(false), for: inputs[2], in: form)
        #expect(model.detailClosing(of: "a") == .now)
        // Clearing a value the program sent is an edit.
        model.setFormValue(.string(""), for: inputs[0], in: form)
        #expect(model.detailClosing(of: "a") == .asks(form))
        model.cancel(form)
        #expect(model.detailClosing(of: "a") == .now)
        await model.stop()
    }

    @Test func closingWaitsForARunningSubmitAndAsksAfterAFailedOne() async throws {
        let source = FakeSource()
        let model = await started(source, try PanelTabModelBoardTests.boardTree(Self.formRow))
        model.select(["a"])
        let form = try form(model)
        model.setFormValue(.string("new"), for: PanelTabModel.inputs(of: form)[0], in: form)
        source.holdsActs = true
        source.actResult = .failure(ProtocolError(code: .internalError, message: "boom"))
        model.submit(form)
        #expect(model.detailClosing(of: "a") == .waits)
        await waitUntil { source.heldActs.count == 1 }
        source.resumeActs()
        await waitUntil { !model.isSubmitting(form) }
        #expect(model.detailClosing(of: "a") == .asks(form))
        await model.stop()
    }

    @Test func escapeLeavesAnotherFormsFieldAlone() async throws {
        let model = await started(FakeSource(), try PanelTabModelBoardTests.boardTree(Self.formRow))
        let form = try form(model)
        #expect(model.escapeClosesDetail(of: "a"))
        model.editingForm = PanelFormKey(form)
        #expect(model.escapeClosesDetail(of: "a"))
        #expect(!model.escapeClosesDetail(of: "b"))
        await model.stop()
    }

    /// The reload of a kept form failed: its typed values are still there for Retry, so closing asks.
    @Test func closingAKeptFormWhoseReloadFailedAsksToo() async throws {
        let source = FakeSource()
        let loaded = Self.formRow.replacingOccurrences(of: #""title":"A","detail""#, with: #""title":"A","lazyDetail":true,"detail""#)
        let model = await started(source, try PanelTabModelBoardTests.boardTree(loaded))
        model.select(["a"])
        let form = try form(model)
        model.setFormValue(.string("new"), for: PanelTabModel.inputs(of: form)[0], in: form)
        source.actResult = .failure(ProtocolError(code: .unsupported, message: "No network"))
        await draw(source, model, try PanelTabModelBoardTests.boardTree(Self.lazy), at: 2)
        await waitUntil { model.shownDetail(of: "a") == .failed("No network") }
        #expect(model.detailClosing(of: "a") == .asks(form))
        await model.stop()
    }
}
