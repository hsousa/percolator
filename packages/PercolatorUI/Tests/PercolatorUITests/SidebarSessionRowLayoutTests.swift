import CoreGraphics
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Where the Mac's drawn session row puts its parts (#1715): the places `SidebarSessionRowView` gives them.
@Suite(.timeLimit(.minutes(1))) struct SidebarSessionRowLayoutTests {
    private let inset = SidebarMetrics.sessionTextInset(projectLeading: 0)

    @Test func aPlainRowIsOneLineWithItsGlyphAtTheElbow() {
        let layout = SidebarSessionRowLayout(width: 240, leadingInset: inset, titleWidth: 80, trailing: [])
        #expect(layout.height == SidebarMetrics.sessionRowHeight)
        #expect(layout.glyph.midX == SidebarMetrics.gutterCentre(textInset: inset))
        #expect(layout.glyph.midY == SidebarMetrics.sessionElbowY)
        #expect(layout.glyph.size == CGSize(width: SidebarMetrics.glyph, height: SidebarMetrics.glyph))
        #expect(layout.title == CGRect(x: inset, y: SidebarMetrics.sessionRowVerticalPadding, width: 80, height: SidebarMetrics.sessionLineHeight))
        #expect(layout.parentMarker == nil)
        #expect(layout.rollup == nil)
        #expect(layout.childrenToggle == nil)
        #expect(layout.approval == nil)
    }

    @Test func aLongTitleStopsAtTheTrailingPadding() {
        let layout = SidebarSessionRowLayout(width: 200, leadingInset: inset, titleWidth: 900, trailing: [])
        #expect(layout.title.maxX == 200 - SidebarMetrics.sessionTrailingPadding)
    }

    /// From the edge inwards: the chevron, the count, the ↗, each with its gap; the title ends before them.
    @Test func trailingItemsSitAtTheEdgeInOrder() throws {
        let layout = SidebarSessionRowLayout(
            width: 260, leadingInset: inset, titleWidth: 900, trailing: [.parentMarker, .childrenRollup, .childrenToggle], rollupWidth: 20)
        let toggle = try #require(layout.childrenToggle)
        let rollup = try #require(layout.rollup)
        let parent = try #require(layout.parentMarker)
        #expect(toggle.maxX == 260 - SidebarMetrics.sessionTrailingPadding)
        #expect(toggle.width == SidebarMetrics.glyph)
        #expect(rollup.maxX == toggle.minX - Spacing.xs)
        #expect(rollup.width == 20)
        #expect(parent.maxX == rollup.minX - Spacing.s)
        #expect(layout.title.maxX == parent.minX - Spacing.xs)
        for rect in [toggle, rollup, parent] {
            #expect(rect.minY == SidebarMetrics.sessionRowVerticalPadding)
            #expect(rect.height == SidebarMetrics.sessionLineHeight)
        }
    }

    @Test func aRollupWithoutACountTakesNoRoom() {
        let layout = SidebarSessionRowLayout(width: 260, leadingInset: inset, titleWidth: 900, trailing: [.childrenRollup, .childrenToggle])
        #expect(layout.rollup == nil)
        #expect(layout.title.maxX == (layout.childrenToggle?.minX ?? 0) - Spacing.xs)
    }

    @Test func aTitleNeverHasANegativeWidth() {
        let layout = SidebarSessionRowLayout(width: 20, leadingInset: inset, titleWidth: 80, trailing: [.childrenToggle])
        #expect(layout.title.width == 0)
    }

    /// The approval goes under the title line, from the title's edge to the trailing padding, and the row grows by it.
    @Test func anApprovalAddsARowUnderTheTitle() throws {
        let layout = SidebarSessionRowLayout(width: 240, leadingInset: inset, titleWidth: 80, trailing: [], approvalHeight: 22)
        let approval = try #require(layout.approval)
        #expect(approval.minX == inset)
        #expect(approval.maxX == 240 - SidebarMetrics.sessionTrailingPadding)
        #expect(approval.minY == SidebarMetrics.sessionRowVerticalPadding + SidebarMetrics.sessionLineHeight + SidebarMetrics.lineSpacing)
        #expect(approval.height == 22)
        #expect(layout.height == approval.maxY + SidebarMetrics.sessionRowVerticalPadding)
        // The glyph and the title stay where they are in a plain row: the elbow's y is the same in every row.
        #expect(layout.glyph.midY == SidebarMetrics.sessionElbowY)
    }

    // MARK: Tree

    private typealias Segment = SidebarSessionRowLayout.TreeSegment
    private let height = SidebarMetrics.sessionRowHeight

    /// ├: the trunk runs the whole row, the elbow leaves it for the glyph.
    @Test func aRowWithASiblingBelowRunsTheTrunkThrough() {
        let tree = SidebarSessionRowLayout.tree(SidebarTreePosition(projectLeading: 0, isLast: false), height: height)
        let trunk = SidebarMetrics.trunkX(projectLeading: 0)
        let end = SidebarMetrics.sessionGlyphIndent - SidebarMetrics.treeElbowGap
        #expect(tree == [
            .line(from: CGPoint(x: trunk, y: 0), to: CGPoint(x: trunk, y: height)),
            .line(from: CGPoint(x: trunk, y: SidebarMetrics.sessionElbowY), to: CGPoint(x: end, y: SidebarMetrics.sessionElbowY)),
        ])
    }

    /// └: the trunk stops at the elbow with a rounded corner; nothing runs on below.
    @Test func theLastRowEndsTheTrunkWithARoundedElbow() throws {
        let tree = SidebarSessionRowLayout.tree(SidebarTreePosition(projectLeading: 0, isLast: true), height: height)
        let trunk = SidebarMetrics.trunkX(projectLeading: 0)
        let y = SidebarMetrics.sessionElbowY
        let radius = SidebarMetrics.treeElbowRadius
        try #require(tree.count == 3)
        #expect(tree[0] == .line(from: CGPoint(x: trunk, y: 0), to: CGPoint(x: trunk, y: y - radius)))
        #expect(tree[1] == .corner(from: CGPoint(x: trunk, y: y - radius), to: CGPoint(x: trunk + radius, y: y), control: CGPoint(x: trunk, y: y)))
        let lowest = tree.map { segment -> CGFloat in
            switch segment {
            case .line(let from, let to): max(from.y, to.y)
            case .corner(let from, let to, _): max(from.y, to.y)
            }
        }.max()
        #expect(lowest == y)
    }

    /// A parent's children hang off a trunk under its glyph, starting the elbow's gap below it.
    @Test func aParentStartsItsChildrensTrunkUnderItsGlyph() {
        let tree = SidebarSessionRowLayout.tree(SidebarTreePosition(projectLeading: 0, isLast: false, nesting: .parent), height: height)
        let x = SidebarMetrics.childTrunkX(projectLeading: 0)
        #expect(tree.last == .line(
            from: CGPoint(x: x, y: SidebarMetrics.sessionElbowY + SidebarMetrics.glyph / 2 + SidebarMetrics.treeElbowGap),
            to: CGPoint(x: x, y: height)))
    }

    /// A child: the project's trunk runs on only while a top-level row follows its parent; its own elbow is the children's.
    @Test func aChildDrawsTheProjectsTrunkOnlyWhileItContinues() {
        let trunk = SidebarMetrics.trunkX(projectLeading: 0)
        let outer = Segment.line(from: CGPoint(x: trunk, y: 0), to: CGPoint(x: trunk, y: height))
        let continues = SidebarSessionRowLayout.tree(
            SidebarTreePosition(projectLeading: 0, isLast: false, nesting: .child(trunkContinues: true)), height: height)
        let ends = SidebarSessionRowLayout.tree(
            SidebarTreePosition(projectLeading: 0, isLast: false, nesting: .child(trunkContinues: false)), height: height)
        #expect(continues.first == outer)
        #expect(!ends.contains(outer))
        let childTrunk = SidebarMetrics.childTrunkX(projectLeading: 0)
        #expect(ends == [
            .line(from: CGPoint(x: childTrunk, y: 0), to: CGPoint(x: childTrunk, y: height)),
            .line(
                from: CGPoint(x: childTrunk, y: SidebarMetrics.sessionElbowY),
                to: CGPoint(x: SidebarMetrics.childElbowEnd(projectLeading: 0), y: SidebarMetrics.sessionElbowY)),
        ])
    }

    /// The drawn lines are the SwiftUI shape's (`SidebarTreeElbow`, the iOS rows'): same box, whatever the position.
    @Test func theSegmentsCoverWhatTheSwiftUIShapeDraws() {
        let nestings: [SidebarTreeNesting] = [.top, .parent, .child(trunkContinues: true), .child(trunkContinues: false)]
        for nesting in nestings {
            for isLast in [true, false] {
                let position = SidebarTreePosition(projectLeading: 4, isLast: isLast, nesting: nesting)
                let shape = SidebarTreeElbow(projectLeading: 4, isLast: isLast, elbowY: SidebarMetrics.sessionElbowY, nesting: nesting)
                    .path(in: CGRect(x: 0, y: 0, width: 240, height: height)).boundingRect
                var box = CGRect.null
                for segment in SidebarSessionRowLayout.tree(position, height: height) {
                    switch segment {
                    case .line(let from, let to): box = box.union(CGRect(origin: from, size: .zero)).union(CGRect(origin: to, size: .zero))
                    case .corner(let from, let to, _): box = box.union(CGRect(origin: from, size: .zero)).union(CGRect(origin: to, size: .zero))
                    }
                }
                #expect(abs(box.minX - shape.minX) < 0.01 && abs(box.maxX - shape.maxX) < 0.01, "\(nesting) last=\(isLast)")
                #expect(abs(box.minY - shape.minY) < 0.01 && abs(box.maxY - shape.maxY) < 0.01, "\(nesting) last=\(isLast)")
            }
        }
    }
}
