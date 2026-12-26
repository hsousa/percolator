import SwiftUI

/// Sizing of the queue's popover. Pure.
public enum BuildQueuePopoverMetrics {
    /// The narrowest job detail (its events and output stack, `SlotJobDetailLayout`).
    static let minJobDetail: CGFloat = 360
    /// The popover's arrow, borders and a margin to the screen's edge.
    static let chrome: CGFloat = 32

    /// The job detail's width with `room` points on screen beside the card: its full width, less where the list and it
    /// don't both fit (a small screen, a window near the edge), so opening it doesn't push the popover over the card.
    public static func jobDetailWidth(room: CGFloat) -> CGFloat {
        min(ContentWidth.slotJobPopover, max(minJobDetail, room - ContentWidth.buildQueueList - chrome))
    }
}

/// The footer card's popover (`build-queue-popover`, #1378): the whole queue (`list`), and beside it the `detail` of the
/// selected row, which widens it. Opens with the focus on itself, not on the first row's Cancel (#1624): Space and Return
/// press nothing until Tab moves on to a button.
public struct BuildQueuePopover<QueueList: View, Detail: View>: View {
    private let selection: BuildQueuePresentation.Selection?
    private let list: QueueList
    private let detail: (BuildQueuePresentation.Selection) -> Detail
    @FocusState private var restsFocus: Bool

    public init(
        selection: BuildQueuePresentation.Selection?, @ViewBuilder list: () -> QueueList,
        @ViewBuilder detail: @escaping (BuildQueuePresentation.Selection) -> Detail
    ) {
        self.selection = selection
        self.list = list()
        self.detail = detail
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 0) {
            list
                .padding(Spacing.l)
                .frame(width: ContentWidth.buildQueueList)
            if let selection {
                Divider()
                // Another row is another detail: its lease and samples start over.
                detail(selection).id(selection)
            }
        }
        .fixedSize()
        .background(alignment: .topLeading) { focusRest }
        .defaultFocus($restsFocus, true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("build-queue-popover")
    }

    /// Holds the opening focus. A sibling of the content, never a modifier on it: `focusEffectDisabled` reaches descendants
    /// and would take the buttons' rings. `.activate`: focusable whenever the buttons are.
    private var focusRest: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .focusable(interactions: .activate)
            .focusEffectDisabled()
            .focused($restsFocus)
            .accessibilityHidden(true)
    }
}
