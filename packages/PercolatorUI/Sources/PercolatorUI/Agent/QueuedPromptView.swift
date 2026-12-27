import PercolatorProtocol
import SwiftUI

/// A prompt waiting for the running turn to end, or sent into it and not read yet (#1512): the prompt block, dimmed, with
/// a caption saying which (and whether the queue is held). Its actions come from `MessageChrome` like any top-level message's.
struct QueuedPromptView: View {
    let prompt: QueuedPrompt
    let paused: Bool
    let rowID: String
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Remembers that the row faded in, so a recreated or reused cell (scrolled away and back) doesn't replay it.
    @Environment(\.transcriptRowState) private var rowState

    /// The queued look: the prompt's own block, faded so it reads as not sent yet.
    nonisolated static let opacity = 0.55

    nonisolated static func caption(paused: Bool, delivered: Bool = false) -> String {
        if delivered { return String(localized: "Delivered", bundle: #bundle) }
        return paused ? String(localized: "Queued · paused", bundle: #bundle) : String(localized: "Queued", bundle: #bundle)
    }

    var body: some View {
        let caption = Self.caption(paused: paused, delivered: prompt.isDelivered)
        VStack(alignment: .trailing, spacing: Spacing.xs) {
            PromptBlock(message: UserMessage(id: prompt.id, text: prompt.text.trimmingBlankLines, parentToolUseID: nil, attachments: prompt.attachments, notes: prompt.notes))
                .opacity(Self.opacity)
            // A plain `Text`: on macOS its string is the static text's accessibility value (an `.accessibilityLabel`
            // equal to it changes nothing, the label stays empty), so UI tests read `value`.
            Text(verbatim: caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("queued-caption-\(rowID)")
        }
        // Right-aligned like the prompt bubble, the caption under its trailing edge.
        .frame(maxWidth: .infinity, alignment: .trailing)
        // Fades in once as it joins the queue (the table inserts rows without animation, so the row animates itself).
        .opacity(appeared || rowState?.hasEntered(rowID) == true ? 1 : 0)
        .onAppear {
            if rowState?.markEntered(rowID) ?? true {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { appeared = true }
            } else {
                appeared = true
            }
        }
    }
}
