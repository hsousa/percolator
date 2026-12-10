import SwiftUI

/// The live line at the end of the transcript while the agent works (#579, #654): the rising bubbles (still under Reduce
/// Motion), the turn's word, and its elapsed time once it is worth showing. Never while a call runs (#1100: the call's
/// row says it). One line at one height: only its words change, so it never moves the transcript end.
struct TurnActivityRow: View {
    let activity: TurnActivity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The bubbles follow the text size (`TurnActivityMetrics.markSize` at the default body size, scaled with it).
    @ScaledMetric(relativeTo: .body) private var markSize = TurnActivityMetrics.markSize(bodySize: TranscriptType.defaultBodySize)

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
                .font(TranscriptType.prose)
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
            .font(TranscriptType.prose)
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

    /// The drawn row's twin (#654, `StatusRowLayout.activity`): the bubbles, the turn's word in the brand colour at body
    /// size and its time at the trailing edge; a new word crossfades in each `TurnActivityWords.period`. No start: the first word, still.
    private var line: some View {
        HStack(spacing: Spacing.m) {
            BubbleMarkView(color: .brand)
                .frame(width: markSize, height: markSize)
                .frame(width: ToolLine.tileSize)
                .accessibilityHidden(true)
            if let start = activity.startedAt {
                // Once a second, from the turn's start so the seconds change on the second.
                TimelineView(.periodic(from: start, by: 1)) { context in
                    words(start: start, now: context.date)
                }
            } else {
                words(start: nil, now: Date())
            }
        }
        .font(TranscriptType.prose)
        .frame(maxWidth: .infinity, minHeight: ToolLine.tileSize, alignment: .leading)
        // Plain words: a pun or a time that changes would make VoiceOver repeat the row.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: TurnActivityRules.text(.working)))
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier(TurnActivity.rowID)
    }

    /// The word, then the time when it is worth showing; the word cut at its end when the row is too narrow.
    private func words(start: Date?, now: Date) -> some View {
        let word = TurnActivityWords.word(since: start, now: now)
        return HStack(spacing: Spacing.s) {
            Text(verbatim: word)
                .foregroundStyle(.brand)
                .lineLimit(1)
                .contentTransition(.opacity)
                .animation(reduceMotion ? nil : .easeInOut(duration: TurnActivityWords.fade), value: word)
            Spacer(minLength: 0)
            if let elapsed = TurnActivityRules.elapsed(since: start, now: now) {
                Text(verbatim: elapsed)
                    .font(TranscriptType.metadata)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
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
