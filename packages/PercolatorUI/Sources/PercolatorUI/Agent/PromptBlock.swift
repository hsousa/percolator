import PercolatorProtocol
import SwiftUI

/// A user prompt: a quiet bubble on the right, in a neutral fill (never the project tint), at most
/// `PromptBubbleMetrics.widthFraction` of the row wide and hugging shorter text. A prompt taller than the clamp shows
/// its top under a fade with a Show more toggle; expanded, all of it with Show less. Whether it overflows is decided at
/// layout time (`ViewThatFits`), so a reused cell lays out right on its first pass. Geometry: `PromptBubbleMetrics`,
/// which the drawn bubble (`PromptLayout`) shares.
public struct PromptBlock: View {
    let message: UserMessage
    /// Used where no `TranscriptRowState` is in the environment.
    @State private var localExpanded: Set<String> = []
    @Environment(\.transcriptRowState) private var rowState
    @Environment(\.knownCommands) private var commands
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The prose body size, following Dynamic Type: the text's line spacing scales with it.
    @ScaledMetric(relativeTo: .body) private var bodySize = TranscriptType.defaultBodySize

    public init(message: UserMessage) { self.message = message }

    private var expanded: Bool { isExpanded(message.id) }
    private func toggle() { toggle(message.id) }

    private func isExpanded(_ key: String) -> Bool {
        rowState?.isExpanded(key, default: false) ?? localExpanded.contains(key)
    }

    private func toggle(_ key: String) {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            if let rowState { rowState.toggle(key, default: false) } else { localExpanded.formSymmetricDifference([key]) }
        }
    }

    /// A message made from notes (#1645).
    private var card: PromptNotesCard? { PromptNotesCard(message: message) }

    @ViewBuilder private var bubble: some View {
        if let card {
            PromptNotesCardView(card: card, messageID: message.id, isExpanded: isExpanded, toggle: toggle)
        } else {
            content
        }
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: PromptBubbleMetrics.attachmentRowSpacing) {
            if card != nil || !message.text.isEmpty {
                TrailingFractionLayout(fraction: PromptBubbleMetrics.widthFraction) {
                    bubble
                        .padding(.horizontal, PromptBubbleMetrics.horizontalPadding)
                        .padding(.vertical, PromptBubbleMetrics.verticalPadding)
                        .background(.fill.secondary, in: .rect(cornerRadius: PromptBubbleMetrics.cornerRadius, style: .continuous))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("prompt-bubble-\(message.id)")
                }
            }
            // Under the bubble and outside its clamp, so Show more never hides it.
            if !PromptAttachmentRow.items(message.attachments).isEmpty {
                TrailingFractionLayout(fraction: PromptBubbleMetrics.widthFraction) {
                    PromptAttachmentRow(attachments: message.attachments ?? [], rowID: message.id)
                }
            }
        }
    }

    /// The text alone when it fits under the clamp (`ViewThatFits` measures its natural height at the bubble's width
    /// against the proposed clamp height), else the clamped or expanded text with its toggle.
    private var content: some View {
        ClampProposalLayout(height: PromptBubbleMetrics.clampHeight) {
            ViewThatFits(in: .vertical) {
                text
                VStack(alignment: .leading, spacing: 0) {
                    // Cross-fades under `toggle()`'s `Motion.toggle` animation (none under Reduce Motion).
                    if expanded { text.transition(.opacity) } else { clamped.transition(.opacity) }
                    toggleButton
                }
            }
        }
    }

    /// Its Markdown, attachment tokens and commands as styled runs when it has any (`PromptTokenRuns`), else the plain text. The raw `message.text`
    /// stays what the accessibility label, Copy and retry use.
    private var text: some View {
        bodyText
            .font(TranscriptType.prose)
            .lineSpacing(TranscriptType.lineSpacing(bodySize: bodySize))
            .multilineTextAlignment(.leading)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var bodyText: Text {
        if let runs = PromptTokenRuns.attributed(text: message.text, attachments: message.attachments, commands: commands) {
            Text(runs)
        } else {
            Text(verbatim: message.text)
        }
    }

    /// The top `clampHeight` of the text, fading out over its last `fadeHeight`. The text below still lays out (clipping
    /// only hides it), so hit-testing is cut to the drawn frame (no selection starting in invisible text) and the
    /// accessibility subtree is one element over that frame reading the whole prompt (the fade is visual only).
    private var clamped: some View {
        text
            .frame(height: PromptBubbleMetrics.clampHeight, alignment: .top)
            .clipped()
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: PromptBubbleMetrics.fadeHeight)
                }
            }
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: message.text))
            .accessibilityAddTraits(.isStaticText)
    }

    private var toggleButton: some View {
        Button { toggle() } label: {
            Text(expanded ? "Show less" : "Show more", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(height: PromptBubbleMetrics.toggleHeight, alignment: .bottom)
        .accessibilityValue(expanded ? Text("Expanded", bundle: .module) : Text("Collapsed", bundle: .module))
        .accessibilityIdentifier("prompt-show-more-\(message.id)")
    }
}

/// A subagent's task prompt (a nested `UserMessage`, inside `SubagentBlock`, or the task detail's first row): an agent
/// wrote it, so it is Markdown, leading, selectable, in the secondary style; no bubble, clamp or caption, since only the
/// person's own prompts are bubbles.
struct SubagentPrompt: View {
    let message: UserMessage

    var body: some View {
        // Parsed in place (the streaming path: its blocks equal the finished parse), so the row has its height at once,
        // never an empty first measure while an off-main parse lands.
        MarkdownBlock(text: message.text, isStreaming: true)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("subagent-prompt-\(message.id)")
    }
}

/// The agent's quick reply to a message sent into its running turn (#1512): its label, then Markdown in the secondary
/// style, at the leading edge like any reply (drawn: `TranscriptLayoutBuilder.quickReply`).
struct QuickReplyView: View {
    let id: String
    let text: String

    nonisolated static var label: String { String(localized: "Quick reply", bundle: #bundle) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(verbatim: Self.label).font(.caption).foregroundStyle(.secondary)
            MarkdownBlock(text: text, isStreaming: true).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }
}

/// Takes the whole proposed width and places its one child against the trailing edge, proposing it `fraction` of that
/// width; the child may be narrower (a bubble hugging short text). Unlike `containerRelativeFrame`, this resolves against
/// the proposal, so it works where the row is measured by fitting size (a transcript cell).
struct TrailingFractionLayout: Layout {
    let fraction: Double

    private func childProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        guard let width = proposal.width, width.isFinite else { return ProposedViewSize(width: nil, height: proposal.height) }
        return ProposedViewSize(width: max(width * fraction, 0), height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(childProposal(proposal))
        guard let width = proposal.width, width.isFinite else { return size }
        return CGSize(width: max(width, size.width), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let size = child.sizeThatFits(childProposal(ProposedViewSize(width: bounds.width, height: proposal.height)))
        child.place(
            at: CGPoint(x: bounds.maxX - size.width, y: bounds.minY), anchor: .topLeading,
            proposal: ProposedViewSize(width: size.width, height: size.height)
        )
    }
}

/// Proposes its one child the clamp height (whatever height it is offered) and reports the child's own size, so the
/// `ViewThatFits` inside picks the unclamped text exactly when its natural height fits under the clamp, even where the
/// row is measured with an unbounded height.
struct ClampProposalLayout: Layout {
    let height: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: height)
        )
    }
}
