import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `PanelTabModel`'s grid and board (#1421): selection over tiles and cards, and card moves shown at once, snapped back
/// when the act or its run fails, settled by the next tree.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabModelBoardTests {
    typealias FakeSource = PanelTabModelTests.FakeSource

    static func boardTree(_ todo: String = #"{"id":"a","title":"A"},{"id":"b","title":"B"}"#, doing: String = "") throws -> PanelTree {
        try PanelTabModelTests.tree(#"""
        {"panelAPI":1,"body":{"kind":"board","move":"mv","columns":[
          {"id":"todo","title":"To do","cards":[\#(todo)]},
          {"id":"doing","title":"Doing","cards":[\#(doing)]},
          {"id":"done","title":"Done","droppable":false,"cards":[]}]}}
        """#)
    }

    static func gridTree(_ tiles: String = #"{"id":"t1","title":"One"},{"id":"t2","title":"Two"}"#) throws -> PanelTree {
        try PanelTabModelTests.tree(#"{"panelAPI":1,"body":{"kind":"grid","tiles":[\#(tiles)]}}"#)
    }

    private func started(_ source: FakeSource) async -> PanelTabModel {
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: ManualClock())
        model.start()
        await waitUntil { model.phase != .loading }
        return model
    }

    private func column(_ model: PanelTabModel, _ id: String) -> [String] {
        model.board?.columns.first { $0.id == id }?.cards.map(\.id) ?? []
    }

    @Test func selectionKeepsTilesAndCardsStillInTheTree() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.gridTree()))
        let model = await started(source)
        model.select(["t1", "t2"])
        source.emit(PanelTabModelTests.view(try Self.gridTree(#"{"id":"t2","title":"Two"}"#), at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        #expect(model.selection == ["t2"])
        #expect(model.grid?.tiles.map(\.id) == ["t2"])

        source.emit(PanelTabModelTests.view(try Self.boardTree(), at: 3))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 3) }
        #expect(model.selection.isEmpty)
        model.select(["b"])
        source.emit(PanelTabModelTests.view(try Self.boardTree(), at: 4))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 4) }
        #expect(model.selection == ["b"])
        #expect(source.acts.isEmpty, "selecting a tile or card asks nothing")
        await model.stop()
    }

    @Test func aMoveShowsAtOnceAndSnapsBackWhenTheActFails() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.boardTree()))
        let model = await started(source)
        source.holdsActs = true
        source.actResult = .failure(ProtocolError(code: .unsupported, message: "No moves yet"))
        #expect(model.moveCard("a", to: "doing"))
        #expect(column(model, "todo") == ["b"])
        #expect(column(model, "doing") == ["a"])
        #expect(model.isMoving(card: "a"))
        #expect(!model.moveCard("a", to: "todo"), "one move per card at a time")
        #expect(!model.canMove(card: "a"))
        #expect(model.canMove(card: "b"))
        #expect(model.moveTargets(of: "a").isEmpty)
        await waitUntil { source.heldActs.count == 1 }
        #expect(source.acts == [.move(PanelMove(callback: "mv", card: "a", from: "todo", to: "doing", index: 0))])
        source.resumeActs()
        await waitUntil { !model.isMoving(card: "a") }
        #expect(column(model, "todo") == ["a", "b"])
        #expect(model.actionError == "No moves yet")
        await model.stop()
    }

    @Test func anAnsweredMoveStaysUntilTheNextTreeDecides() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.boardTree()))
        let model = await started(source)
        #expect(model.moveCard("b", to: "todo", before: "a"))
        await waitUntil { !model.hasActInFlight }
        #expect(column(model, "todo") == ["b", "a"])
        // The program kept its order: the tree wins.
        source.emit(PanelTabModelTests.view(try Self.boardTree(), at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        #expect(column(model, "todo") == ["a", "b"])
        await model.stop()
    }

    @Test func aTreeThatOvertakesTheAnswerStillSettlesTheMove() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.boardTree()))
        let model = await started(source)
        source.holdsActs = true
        #expect(model.moveCard("a", to: "doing"))
        await waitUntil { source.heldActs.count == 1 }
        // The program's tree (it kept the card) arrives before the act's answer.
        source.emit(PanelTabModelTests.view(try Self.boardTree(), at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        source.resumeActs()
        await waitUntil { !model.hasActInFlight }
        #expect(column(model, "todo") == ["a", "b"])
        #expect(column(model, "doing").isEmpty)
        await model.stop()
    }

    @Test func aFailedRunThatOvertakesTheAnswerStillSettlesTheMove() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.boardTree()))
        let model = await started(source)
        source.holdsActs = true
        #expect(model.moveCard("a", to: "doing"))
        await waitUntil { source.heldActs.count == 1 }
        source.emit(PanelTabModelTests.view(try Self.boardTree(), at: 1, running: true))
        await waitUntil { model.view?.running == true }
        source.emit(PanelTabModelTests.view(try Self.boardTree(), at: 1))
        await waitUntil { model.view?.running == false }
        source.resumeActs()
        await waitUntil { !model.hasActInFlight }
        #expect(column(model, "todo") == ["a", "b"])
        await model.stop()
    }

    @Test func aRunThatFailsAfterTheMoveAnsweredSnapsItBack() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.boardTree()))
        let model = await started(source)
        #expect(model.moveCard("a", .next))
        await waitUntil { !model.hasActInFlight }
        #expect(column(model, "doing") == ["a"])
        source.emit(PanelTabModelTests.view(try Self.boardTree(), at: 1, running: true))
        source.emit(PanelTabModelTests.view(try Self.boardTree(), at: 1))
        await waitUntil { column(model, "doing").isEmpty }
        #expect(column(model, "todo") == ["a", "b"])
        await model.stop()
    }

    @Test func aSecondCardMovesWhileTheFirstRunsAndEachFailureUndoesOnlyItself() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.boardTree()))
        let model = await started(source)
        source.holdsActs = true
        #expect(model.moveCard("a", to: "doing"))
        #expect(model.moveCard("b", to: "doing"))
        #expect(column(model, "doing") == ["a", "b"])
        await waitUntil { source.heldActs.count == 2 }
        source.heldActs.removeFirst().resume()
        await waitUntil { !model.isMoving(card: "a") }
        source.actResult = .failure(ProtocolError(code: .internalError, message: "boom"))
        source.resumeActs()
        await waitUntil { !model.hasActInFlight }
        #expect(column(model, "todo") == ["b"])
        #expect(column(model, "doing") == ["a"])
        #expect(model.actionError == "boom")
        await model.stop()
    }

    @Test func keyboardAndMenuMovesSkipLockedColumnsAndRefuseAtTheEdges() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.boardTree(doing: #"{"id":"d","title":"D","disabled":true}"#)))
        let model = await started(source)
        #expect(!model.moveCard("a", .previous))
        #expect(model.moveTargets(of: "a").map(\.id) == ["doing"])
        #expect(model.moveTargets(of: "d").isEmpty, "a disabled card doesn't move")
        #expect(!model.canMove(card: "d"))
        #expect(!model.canMove(card: "zz"))
        #expect(!model.moveCard("d", .previous))
        #expect(!model.moveCard("a", to: "done"))
        #expect(source.acts.isEmpty)
        await model.stop()
    }

    @Test func aBoardWithoutAMoveCallbackNeverMoves() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.tree(
            #"{"panelAPI":1,"body":{"kind":"board","columns":[{"id":"x","title":"X","cards":[{"id":"a","title":"A"}]},{"id":"y","title":"Y","cards":[]}]}}"#)))
        let model = await started(source)
        #expect(model.moveTargets(of: "a").isEmpty)
        #expect(!model.canMove(card: "a"))
        #expect(!model.moveCard("a", to: "y"))
        #expect(model.grid == nil)
        #expect(source.acts.isEmpty)
        await model.stop()
    }
}
