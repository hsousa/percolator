import SwiftUI

extension EnvironmentValues {
    /// Markdown's prose wraps in steps while a divider is dragged (`PanelStepped`); a panel's only.
    @Entry var stepsProse = false
}

/// Text that wraps, in its room; while a divider beside it is dragged, in up to a step less (#1696): wrapping and drawing it
/// again was most of what a detail cost a step, and its end is ragged anyway. Never around a fill or a border: its edge would jump.
struct PanelStepped<Content: View>: View {
    /// The text's, or about: texts of different lengths step at different widths, or all would wrap again in the same frame.
    let length: Int
    @ViewBuilder let content: Content
    @Environment(\.panesResizing) private var resizing

    var body: some View {
        PanelStepLayout(resizing: resizing, phase: PanelStepLayout.phase(length: length)) { content }
    }
}

struct PanelStepLayout: Layout {
    /// The room it had before the drag: text whose room a drag never changes (a column at its cap) must not move.
    struct Cache { var rest: CGFloat? }

    let resizing: Bool
    let phase: CGFloat

    static let step: CGFloat = 16

    static func phase(length: Int) -> CGFloat { CGFloat(length * 5 % Int(step)) }

    static func width(room: CGFloat, rest: CGFloat?, resizing: Bool, phase: CGFloat) -> CGFloat {
        // A few points wide it would be all steps.
        guard resizing, room != rest, room.isFinite, room > step * 4 else { return room }
        return ((room - phase) / step).rounded(.down) * step + phase
    }

    private func stepped(_ proposal: ProposedViewSize, _ cache: Cache) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width.map { Self.width(room: $0, rest: cache.rest, resizing: resizing, phase: phase) }, height: proposal.height)
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    /// Kept: a drag's start is an update too.
    func updateCache(_ cache: inout Cache, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        subviews.first?.sizeThatFits(stepped(proposal, cache)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if !resizing { cache.rest = proposal.width }
        subviews.first?.place(at: bounds.origin, proposal: stepped(proposal, cache))
    }
}
