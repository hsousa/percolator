import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1338: the host core spaces rows by `TranscriptGap`, never the rows themselves: each row's height = its own + the
/// gap below it (it owns that gap: its strip, hover and accessibility stay in its cell), a neighbour of another kind
/// moves the gap, the edges are fixed.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptGapHostTests {
    typealias Core = TranscriptHostCoreTests

    static func tool(_ id: String) -> TranscriptRow {
        .tool(ToolRow(id: id, name: "Bash", input: .object([:]), result: nil, children: []))
    }

    static let activity = TranscriptRow.activity(TurnActivity(status: .thinking, startedAt: nil))
    static let prompt = TranscriptRow.prompt(UserMessage(id: "p", text: "Hi", parentToolUseID: nil))

    @Test func eachRowCarriesTheGapBelowIt() {
        let (core, viewport) = Core.make()
        defer { withExtendedLifetime(viewport) {} }
        Core.update(core, [Self.prompt, Core.text("r"), Self.tool("a"), Self.tool("b"), Self.activity])
        #expect(core.gap(belowItem: 0) == TranscriptGap.message, "prompt → reply")
        #expect(core.gap(belowItem: 1) == TranscriptGap.message, "reply → tool")
        #expect(core.gap(belowItem: 2) == TranscriptGap.work)
        #expect(core.gap(belowItem: 3) == TranscriptGap.work)
        #expect(core.gap(belowItem: 4) == TranscriptGap.bottom, "the last row: the bottom edge")
        for index in 0 ..< 5 {
            #expect(core.height(ofItem: index) == TranscriptColumn.placeholderHeight + core.gap(belowItem: index))
        }
        #expect(core.gap(belowItem: core.items.count - 1) == 0, "the bottom spacer has no gap")
        #expect(core.height(ofItem: core.items.count - 1) == TranscriptHostCore.endSpacer, "the end's edge is the last row's")
        #expect(core.topInset == TranscriptGap.top)
    }

    /// The live line under a reply sits where the activity row did (and where its group will): the reply's gap is the same.
    @Test func theLiveLineSitsWhereTheActivityRowDid() {
        let (core, viewport) = Core.make()
        defer { withExtendedLifetime(viewport) {} }
        Core.update(core, [Core.text("r"), Self.activity])
        let activityGap = core.gap(belowItem: 0)
        let live = ToolGroup(members: [.tool(ToolRow(id: "a", name: "Bash", input: .object([:]), result: nil, children: []))],
                             live: ToolGroup.LiveSlot(startedAt: nil))
        Core.update(core, [Core.text("r"), .toolGroup(live)])
        #expect(core.gap(belowItem: 0) == activityGap)
        #expect(activityGap == TranscriptGap.message)
    }

    /// A row landing between two others changes the gap of the one above it: the view is told its height, though that
    /// row itself didn't change.
    @Test func aNewNeighbourMovesTheGapOfTheRowAboveIt() {
        let (core, viewport) = Core.make()
        Core.update(core, [Self.tool("a"), Self.tool("b")])
        viewport.heightNotes.removeAll()
        Core.update(core, [Self.tool("a"), Core.text("r"), Self.tool("b")])
        #expect(core.gap(belowItem: 0) == TranscriptGap.message)
        #expect(viewport.heightNotes.contains { $0.contains(0) }, "a's gap went 6 → 24")
    }

    @Test func aRemovedNeighbourMovesTheGapBack() {
        let (core, viewport) = Core.make()
        Core.update(core, [Self.tool("a"), Core.text("r"), Self.tool("b")])
        viewport.heightNotes.removeAll()
        Core.update(core, [Self.tool("a"), Self.tool("b")])
        #expect(core.gap(belowItem: 0) == TranscriptGap.work)
        #expect(viewport.heightNotes.contains { $0.contains(0) })
    }

    /// A row appended under the last one: the last one's gap goes from the end's to the pair's.
    @Test func anAppendedRowMovesTheLastRowsGap() {
        let (core, viewport) = Core.make()
        Core.update(core, [Self.tool("a")])
        #expect(core.gap(belowItem: 0) == TranscriptGap.bottom)
        viewport.heightNotes.removeAll()
        Core.update(core, [Self.tool("a"), Self.tool("b")])
        #expect(core.gap(belowItem: 0) == TranscriptGap.work)
        #expect(viewport.heightNotes.contains { $0.contains(0) })
    }

    /// A row changing kind in place (a reload, as a streamed chunk's commit) moves the gap of the row above it.
    @Test func aRowChangingKindInPlaceMovesTheGapAboveIt() {
        let (core, viewport) = Core.make()
        Core.update(core, [Self.tool("a"), Core.text("x")])
        #expect(core.gap(belowItem: 0) == TranscriptGap.message)
        viewport.heightNotes.removeAll()
        Core.update(core, [Self.tool("a"), Self.tool("x")])
        #expect(core.gap(belowItem: 0) == TranscriptGap.work)
        #expect(viewport.heightNotes.contains { $0.contains(0) }, "a's gap went 24 → 6")
    }

    /// The space a row keeps above it where it's scrolled to: the row above's gap; Load earlier's related; none first.
    @Test func theGapAboveARowIsTheOneAboves() {
        let (core, viewport) = Core.make()
        defer { withExtendedLifetime(viewport) {} }
        Core.update(core, [Self.tool("a"), Core.text("r")], loadEarlier: true)
        #expect(core.gap(aboveItem: 0) == 0)
        #expect(core.gap(aboveItem: 1) == TranscriptGap.related, "under Load earlier")
        #expect(core.gap(aboveItem: 2) == TranscriptGap.message, "tool → reply")
    }

    @Test func loadEarlierHasNoGap() {
        let (core, viewport) = Core.make()
        defer { withExtendedLifetime(viewport) {} }
        Core.update(core, [Core.text("r")], loadEarlier: true)
        #expect(core.gap(belowItem: 0) == 0)
        #expect(core.height(ofItem: 0) == viewport.loadEarlierHeight)
    }

    // MARK: iOS geometry

    @Test func aCellSitsOverItsGapInTheStack() {
        let geometry = TranscriptStackGeometry(topInset: 16, heights: [68, 30], gaps: [24, 24])
        #expect(geometry.contentRect(ofItem: 0, width: 100) == CGRect(x: 0, y: 16, width: 100, height: 44))
        #expect(geometry.contentRect(ofItem: 1, width: 100) == CGRect(x: 0, y: 16 + 68, width: 100, height: 6))
        var moved = geometry
        moved.setHeights([0: 50], gaps: [0: 6])
        #expect(moved.contentRect(ofItem: 0, width: 100) == CGRect(x: 0, y: 16, width: 100, height: 44))
        #expect(abs(Double(moved.contentRect(ofItem: 1, width: 100).minY) - 66) < 0.001)
        #expect(moved.hit(atOffset: 16 + 44 + 1) == .item(0), "the gap is the item's: no hole between items")
    }

    @Test func theHighlightCoversTheContentAndAWorkGapAroundIt() {
        let row = CGRect(x: 0, y: 100, width: 300, height: 74)
        #expect(TranscriptGap.highlight(of: row, gap: 24) == CGRect(x: 0, y: 94, width: 300, height: 62))
        #expect(TranscriptGap.content(of: row, gap: 200) == CGRect(x: 0, y: 100, width: 300, height: 0), "never past the row")
    }
}
