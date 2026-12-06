import SwiftUI

/// The live line at the end of the transcript while the agent works (#579): the working spinner (still under Reduce
/// Motion), what the agent is doing, and the turn's elapsed time once it is worth showing. Never while a call runs
/// (#1100: the call's row says it). One line at one height: only its words change, so it never moves the transcript end.
struct TurnActivityRow: View {
    let activity: TurnActivity

    var body: some View {
        if activity.status == .compacting {
            compactingCard
        } else {
            line
        }
    }

    /// The compacting card (#910), the SwiftUI twin of `StatusRowLayout.compacting`: title, the indeterminate bar (Claude
    /// reports no progress) and what happens with the time. The words are one element, the time never read.
    private var compactingCard: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(verbatim: TurnActivityRules.text(.compacting))
                .font(.callout)
                .lineLimit(1)
            CompactionBar()
                .frame(height: TurnActivityMetrics.barHeight)
                .accessibilityHidden(true)
            HStack(spacing: Spacing.s) {
                Text("Summarizing earlier messages", bundle: #bundle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let start = activity.startedAt {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        if let elapsed = TurnActivityRules.elapsed(since: start, now: context.date) {
                            // The slot is as wide as the longest time, so the card never changes width as it ticks.
                            Text(verbatim: StatusRowLayout.elapsedSample)
                                .hidden()
                                .overlay(alignment: .leading) { Text(verbatim: elapsed) }
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
            }
            .font(.callout)
        }
        .padding(Spacing.m)
        .modifier(CompactingCardWidth())
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: ToolLayout.cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: ToolLayout.cornerRadius).strokeBorder(.quaternary))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: TurnActivityRules.text(.compacting)))
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier(TurnActivity.rowID)
    }

    private var line: some View {
        HStack(spacing: Spacing.s) {
            GlyphSpinner(color: .secondary)
                .frame(width: TurnActivityMetrics.markSize, height: TurnActivityMetrics.markSize)
                .accessibilityHidden(true)
            Text(verbatim: TurnActivityRules.text(activity))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let start = activity.startedAt {
                // Once a second, from the turn's start so the seconds change on the second.
                TimelineView(.periodic(from: start, by: 1)) { context in
                    if let elapsed = TurnActivityRules.elapsed(since: start, now: context.date) {
                        Text(verbatim: elapsed)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
        .font(.callout)
        // A floor, not a cap: the macOS callout line is under it (so the row is exactly the estimate), a larger text
        // size elsewhere grows the row instead of drawing over its neighbours.
        .frame(maxWidth: .infinity, minHeight: TurnActivityMetrics.contentHeight, alignment: .leading)
        // The words only: a time that changes every second would make VoiceOver repeat the row.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: TurnActivityRules.text(activity)))
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier(TurnActivity.rowID)
    }
}

/// The card's width as the drawn card has it: at least `TodoCardLayout.minWidth`, wider when the words need it, never
/// wider than the row (then the words truncate).
private struct CompactingCardWidth: ViewModifier {
    func body(content: Content) -> some View {
        ViewThatFits(in: .horizontal) {
            content.frame(minWidth: TodoCardLayout.minWidth, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
