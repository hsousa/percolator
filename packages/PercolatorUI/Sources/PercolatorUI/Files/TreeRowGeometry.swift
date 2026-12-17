import PercolatorClient
import SwiftUI

/// Where a tree row's parts sit (Files tree, Diff navigator, #1450): indent per depth, the disclosure column, then the
/// icon centred in a `BaseTokens.markSlot` square (scaled with Dynamic Type on iOS), then the gap before the name. One
/// rule for every row kind, so names at one depth start at one x whatever their icon's width.
struct TreeRowGeometry: Equatable {
    var indent: CGFloat
    var disclosureWidth: CGFloat
    var gap: CGFloat
    /// The icon's square slot.
    var slot: CGFloat

    static func files(slot: CGFloat = BaseTokens.markSlot) -> TreeRowGeometry {
        TreeRowGeometry(indent: 14, disclosureWidth: 12, gap: Spacing.s, slot: slot)
    }

    static func diff(slot: CGFloat = BaseTokens.markSlot) -> TreeRowGeometry {
        TreeRowGeometry(indent: 12, disclosureWidth: 10, gap: Spacing.xs, slot: slot)
    }

    /// The row's leading inset (depth levels of indent).
    func leading(depth: Int) -> CGFloat { CGFloat(depth) * indent }

    /// Where the name starts: indent, disclosure column, gap, icon slot, gap.
    func nameInset(depth: Int) -> CGFloat { leading(depth: depth) + disclosureWidth + gap + slot + gap }
}

extension View {
    /// Centres an icon in the tree row's square slot.
    func treeIconSlot(_ geometry: TreeRowGeometry) -> some View {
        frame(width: geometry.slot, height: geometry.slot)
    }
}

extension FileTreeRow {
    /// The name's x for `row`: the same for a folder, a file and a link at one depth.
    static func nameInset(of row: FileTreeModel.Row, slot: CGFloat = BaseTokens.markSlot) -> CGFloat {
        TreeRowGeometry.files(slot: slot).nameInset(depth: row.depth)
    }
}
