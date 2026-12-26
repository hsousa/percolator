import CoreGraphics
import Testing
@testable import PercolatorUI

/// #984: where both drawn cells put their native views over a painted row: slots of shown pieces only, moved into the
/// conversation column and past collapsed folds, a button only where the surface has its action.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptCellPlacementTests {
    static let width = 900.0
    static var x: Double { TranscriptRowPainter.contentX(width: width) }
    static let context = TranscriptLayoutContext(width: 600, bodySize: 15, linkingFiles: false)

    static func piece(_ decorations: [PieceLayout.Decoration], height: Double = 20) -> PieceLayout {
        PieceLayout(texts: [], quoteBar: nil, height: height, decorations: decorations)
    }

    static func placed(_ piece: PieceLayout, y: Double, x: Double = 0, expandedOnly: Bool = false,
                       shownWhen: FoldCondition? = nil) -> RowLayout.PlacedPiece {
        var placed = RowLayout.PlacedPiece(layout: piece, origin: CGPoint(x: x, y: y), quoteBarAbove: 0)
        placed.expandedOnly = expandedOnly
        placed.shownWhen = shownWhen
        return placed
    }

    static let all = TranscriptCellPlacement.Actions(retry: true, openTask: true, openLanding: true, taskKeys: ["tool-1": "task-a"], openDiff: true)

    /// Every native-view decoration lands at its rect moved by the column and its piece's origin.
    @Test func slotsSitInTheColumnAtTheirPieces() {
        let first = Self.piece([.retry(CGRect(x: 1, y: 2, width: 30, height: 10)), .spinner(CGRect(x: 0, y: 0, width: 8, height: 8))])
        let second = Self.piece([
            .indeterminateBar(CGRect(x: 0, y: 1, width: 50, height: 3)), .copyCode(CGRect(x: 5, y: 0, width: 10, height: 10), code: "ls"),
            .openDiff(CGRect(x: 20, y: 0, width: 10, height: 10), path: "a.swift"),
            .openInTasks(CGRect(x: 0, y: 5, width: 40, height: 10), toolID: "tool-1"),
            .landingDetails(CGRect(x: 3, y: 5, width: 40, height: 10), LandingFixtures.landed),
            .spinner(CGRect(x: 2, y: 2, width: 8, height: 8)),
            .bubbles(CGRect(x: 0, y: 3, width: 14, height: 14)),
            .activityWords(ActivityWordsSlot(x: 20, height: 18, baseline: 12, fontSize: 15, timeEnd: 200, timeSize: 12, start: nil)),
        ])
        let layout = RowLayout(id: "r", version: 1, context: Self.context,
                               pieces: [Self.placed(first, y: 0, x: 4), Self.placed(second, y: 20)], height: 40)
        let placement = TranscriptCellPlacement.make(layout, expansion: [:], width: Self.width, actions: Self.all)
        let x = Self.x
        #expect(placement.retry == CGRect(x: x + 5, y: 2, width: 30, height: 10))
        #expect(placement.spinners == [CGRect(x: x + 4, y: 0, width: 8, height: 8), CGRect(x: x + 2, y: 22, width: 8, height: 8)])
        #expect(placement.bars == [CGRect(x: x, y: 21, width: 50, height: 3)])
        #expect(placement.bubbles == [CGRect(x: x, y: 23, width: 14, height: 14)])
        // The words run from their x to the row's end.
        #expect(placement.activityWords?.rect == CGRect(x: x + 20, y: 20, width: Self.context.width - 20, height: 18))
        #expect(placement.copies == [.init(rect: CGRect(x: x + 5, y: 20, width: 10, height: 10), value: "ls")])
        #expect(placement.openDiffs == [.init(rect: CGRect(x: x + 20, y: 20, width: 10, height: 10), value: "a.swift")])
        #expect(placement.openTask == .init(rect: CGRect(x: x, y: 25, width: 40, height: 10), value: "task-a"))
        #expect(placement.landing == .init(rect: CGRect(x: x + 3, y: 25, width: 40, height: 10), summary: LandingFixtures.landed))
    }

    /// No action, no button: Retry without a retry, Open in Tasks without an opener or a task for the call, Open in Diff
    /// Pane without an opener.
    @Test func buttonsNeedTheirActions() {
        let piece = Self.piece([
            .retry(CGRect(x: 0, y: 0, width: 30, height: 10)), .openDiff(CGRect(x: 0, y: 0, width: 10, height: 10), path: "a"),
            .openInTasks(CGRect(x: 0, y: 0, width: 40, height: 10), toolID: "tool-2"),
            .landingDetails(CGRect(x: 0, y: 0, width: 40, height: 10), LandingFixtures.landed),
        ])
        let layout = RowLayout(id: "r", version: 1, context: Self.context, pieces: [Self.placed(piece, y: 0)], height: 20)
        let none = TranscriptCellPlacement.make(layout, expansion: [:], width: Self.width, actions: .init())
        #expect(none.retry == nil)
        #expect(none.openDiffs.isEmpty)
        #expect(none.openTask == nil && none.landing == nil)
        let noTaskForCall = TranscriptCellPlacement.make(layout, expansion: [:], width: Self.width, actions: Self.all)
        #expect(noTaskForCall.openTask == nil, "no task key for tool-2")
        #expect(noTaskForCall.retry != nil)
    }

    /// An expanded-only piece's slots (a thought's text) exist only while the row is expanded.
    @Test func expandedOnlyPiecesPlaceOnlyExpanded() {
        let header = Self.piece([.chevron(CGRect(x: 0, y: 4, width: 10, height: 10))])
        let body = Self.piece([.copyCode(CGRect(x: 0, y: 0, width: 10, height: 10), code: "x")])
        let layout = RowLayout(id: "t", version: 1, context: Self.context,
                               pieces: [Self.placed(header, y: 0), Self.placed(body, y: 20, expandedOnly: true)],
                               height: 40, collapsedHeight: 20, toggle: CGRect(x: 0, y: 0, width: 100, height: 20))
        let collapsed = TranscriptCellPlacement.make(layout, expansion: ["t": false], width: Self.width, actions: Self.all)
        #expect(collapsed.copies.isEmpty)
        #expect(collapsed.chevrons == [.init(rect: CGRect(x: Self.x, y: 4, width: 10, height: 10), value: "t")])
        let expanded = TranscriptCellPlacement.make(layout, expansion: ["t": true], width: Self.width, actions: Self.all)
        #expect(expanded.copies.count == 1)
    }

    /// A collapsed fold hides the slots inside it and moves those below it up by its height; a fold's chevron shows
    /// unless an outer collapsed fold hides it.
    @Test func foldsHideAndMoveSlots() {
        let inside = Self.piece([.spinner(CGRect(x: 0, y: 0, width: 8, height: 8))])
        let below = Self.piece([.copyCode(CGRect(x: 0, y: 0, width: 10, height: 10), code: "c")])
        var layout = RowLayout(id: "g", version: 1, context: Self.context,
                               pieces: [Self.placed(inside, y: 30), Self.placed(below, y: 60)], height: 80)
        layout.folds = [
            Fold(key: "outer", expandsByDefault: true, start: 20, end: 60, toggle: CGRect(x: 0, y: 0, width: 100, height: 20),
                 chevron: CGRect(x: 0, y: 5, width: 10, height: 10)),
            Fold(key: "inner", expandsByDefault: true, start: 40, end: 55, toggle: CGRect(x: 0, y: 25, width: 100, height: 10),
                 chevron: CGRect(x: 0, y: 25, width: 10, height: 10)),
        ]
        let open = TranscriptCellPlacement.make(layout, expansion: [:], width: Self.width, actions: Self.all)
        #expect(open.spinners == [CGRect(x: Self.x, y: 30, width: 8, height: 8)])
        #expect(open.copies.map(\.rect) == [CGRect(x: Self.x, y: 60, width: 10, height: 10)])
        #expect(open.chevrons.map(\.value) == ["outer", "inner"])
        let closed = TranscriptCellPlacement.make(layout, expansion: ["outer": false], width: Self.width, actions: Self.all)
        #expect(closed.spinners.isEmpty)
        #expect(closed.copies.map(\.rect) == [CGRect(x: Self.x, y: 20, width: 10, height: 10)])
        #expect(closed.chevrons.map(\.value) == ["outer"], "the inner chevron lies inside the collapsed band")
    }

    /// A piece shown only in a fold's other state (Show more / Show less) places nothing.
    @Test func piecesForTheOtherFoldStatePlaceNothing() {
        let piece = Self.piece([.spinner(CGRect(x: 0, y: 0, width: 8, height: 8))])
        var layout = RowLayout(id: "o", version: 1, context: Self.context,
                               pieces: [Self.placed(piece, y: 0, shownWhen: FoldCondition(key: "more", expanded: true))], height: 20)
        layout.folds = [Fold(key: "more", expandsByDefault: false, start: 30, end: 40, toggle: .zero)]
        #expect(TranscriptCellPlacement.make(layout, expansion: [:], width: Self.width, actions: Self.all).spinners.isEmpty)
        #expect(TranscriptCellPlacement.make(layout, expansion: ["more": true], width: Self.width, actions: Self.all).spinners.count == 1)
    }

    /// A tap's toggle (#984, both cells): the innermost shown fold's under the point, else the row's own toggle where it
    /// sits in its state; a fold inside a collapsed one takes no tap; outside every toggle, none.
    @Test func togglesUnderAPoint() {
        var layout = RowLayout(id: "g", version: 1, context: Self.context, pieces: [], height: 100, collapsedHeight: 20,
                               toggle: CGRect(x: 0, y: 0, width: 100, height: 20),
                               collapsedToggle: CGRect(x: 0, y: 0, width: 50, height: 20))
        layout.folds = [
            Fold(key: "outer", expandsByDefault: true, start: 40, end: 90, toggle: CGRect(x: 0, y: 20, width: 100, height: 20)),
            Fold(key: "inner", expandsByDefault: false, start: 70, end: 85, toggle: CGRect(x: 0, y: 50, width: 100, height: 20)),
        ]
        let x = Self.x
        func toggle(_ point: CGPoint, _ expansion: Expansion, expanded: Bool = true) -> TranscriptCellPlacement.Toggle? {
            TranscriptCellPlacement.toggle(at: CGPoint(x: point.x + x, y: point.y), in: layout, expansion: expansion,
                                           rowExpanded: expanded, width: Self.width)
        }
        #expect(toggle(CGPoint(x: 10, y: 25), [:]) == .init(key: "outer", defaultValue: true))
        #expect(toggle(CGPoint(x: 10, y: 55), [:]) == .init(key: "inner", defaultValue: false))
        #expect(toggle(CGPoint(x: 10, y: 55), ["outer": false]) == nil, "inside the collapsed outer band")
        #expect(toggle(CGPoint(x: 10, y: 5), [:]) == .init(key: "g", defaultValue: false))
        #expect(toggle(CGPoint(x: 70, y: 5), [:], expanded: false) == nil, "collapsed, the row's toggle is narrower")
        #expect(toggle(CGPoint(x: 10, y: 5), [:], expanded: false) == .init(key: "g", defaultValue: false))
        #expect(toggle(CGPoint(x: -x - 5, y: 5), [:]) == nil, "left of the column")
    }

    /// Clip slots keep their content and take their rect in the cell; tiles take their piece's opacity.
    @Test func clipsAndTiles() {
        let clip = ClipSlot(rect: CGRect(x: 0, y: 0, width: 100, height: 30), contentWidth: 300, content: Self.piece([]))
        let tiles = AttachmentRowSlot(rect: CGRect(x: 10, y: 0, width: 80, height: 40), contentWidth: 80, tiles: [], rowID: "p")
        var tilePiece = Self.placed(Self.piece([.attachments(tiles)]), y: 30)
        tilePiece.opacity = 0.5
        let layout = RowLayout(id: "c", version: 1, context: Self.context,
                               pieces: [Self.placed(Self.piece([.clip(clip)]), y: 0), tilePiece], height: 70)
        let placement = TranscriptCellPlacement.make(layout, expansion: [:], width: Self.width, actions: .init())
        #expect(placement.clips == [clip])
        #expect(placement.clipRects == [CGRect(x: Self.x, y: 0, width: 100, height: 30)])
        #expect(placement.tiles == .init(slot: tiles, rect: CGRect(x: Self.x + 10, y: 30, width: 80, height: 40), opacity: 0.5))
    }
}
