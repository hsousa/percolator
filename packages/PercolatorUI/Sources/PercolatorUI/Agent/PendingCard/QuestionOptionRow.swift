import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// One option row's look (#939), shared by the live card and the read-only record card: the radio or check, the label with
/// its "Recommended" pill and digit keycap, and the description under it.
struct QuestionOptionRowContent<Label: View>: View {
    let selected: Bool
    let multi: Bool
    var description: String?
    var recommended = false
    /// The row's digit: its space is always held, so showing it never re-wraps the row's text.
    var keycap: String?
    var showsKeycap = false
    @ViewBuilder let label: Label

    @Environment(\.transcriptStyle) private var style

    var body: some View {
        HStack(alignment: .top, spacing: style.line.gap) {
            PendingChoiceMark(selected: selected, multi: multi).padding(.top, 1)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack(spacing: Spacing.m) {
                    label
                    if recommended { RecommendedPill() }
                    if let keycap { Keycap(key: keycap).opacity(showsKeycap ? 1 : 0) }
                }
                if let description, !description.isEmpty {
                    InlineMarkdownText(description).font(.body).foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(style.requestCard.card.padding)
        .contentShape(Rectangle())
    }
}

extension QuestionOptionRowContent where Label == AnyView {
    /// An option's own row: its label without the "(Recommended)" suffix, which becomes the pill.
    init(option: QuestionOption, selected: Bool, multi: Bool, keycap: String? = nil, showsKeycap: Bool = false) {
        self.init(
            selected: selected, multi: multi, description: option.description,
            recommended: QuestionDraft.isRecommended(option.label), keycap: keycap,
            showsKeycap: showsKeycap
        ) {
            AnyView(InlineMarkdownText(QuestionDraft.displayLabel(option.label)).font(TranscriptType.prose)
                .fixedSize(horizontal: false, vertical: true))
        }
    }
}

/// The preview pane: every option's preview laid out, stacked, only the shown one visible, so the pane is as big as the
/// largest preview and hovering from option to option never resizes the card (nor moves what is around it).
struct QuestionPreviewPane: View {
    let options: [QuestionOption]
    /// The option whose preview shows; nil = the placeholder.
    let shown: Int?

    @Environment(\.transcriptStyle) private var style

    var body: some View {
        let placeholder = Text("Hover or pick an option to see its preview", bundle: .module)
        VStack(alignment: .leading, spacing: Spacing.m) {
            Group {
                if let shown, options.indices.contains(shown) {
                    Text("Preview · \(QuestionDraft.displayLabel(options[shown].label))", bundle: .module)
                } else {
                    Text("Preview", bundle: .module)
                }
            }
            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            ZStack(alignment: .topLeading) {
                placeholder.font(.body).foregroundStyle(.secondary).opacity(shown == nil ? 1 : 0)
                ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                    if let text = option.preview {
                        QuestionPreviewBox(preview: text, framed: false)
                            .opacity(index == shown ? 1 : 0)
                            .allowsHitTesting(index == shown)
                            .zIndex(index == shown ? 1 : 0)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // An explicit rectangle: the bare style fill rounds its corners to a container shape, inside the card's frame.
        .background(Color.primary.opacity(style.requestCard.card.bandOpacity), in: Rectangle())
        // One element whose label is what the pane shows (selectable preview text would expose it as a value instead).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shown.flatMap { options.indices.contains($0) ? options[$0].preview : nil }.map { Text(verbatim: QuestionDraft.previewText($0)) } ?? placeholder)
        .accessibilityIdentifier("question-preview")
    }
}

/// Options beside the preview pane in a wide column (two fixed halves: a wide preview must not squeeze the options),
/// below them in a narrow one; just the options when no option has a preview.
struct QuestionOptionsLayout<Rows: View>: View {
    let width: Double
    let hasPreviews: Bool
    let options: [QuestionOption]
    let shownPreview: Int?
    @ViewBuilder let rows: Rows

    @Environment(\.transcriptStyle) private var style

    var body: some View {
        if !hasPreviews {
            VStack(alignment: .leading, spacing: 0) { rows }
        } else if QuestionDraft.previewBeside(width: width) {
            let column = max((width - 1) / 2, 0)
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) { rows }.frame(width: column, alignment: .leading)
                Rectangle().fill(Color.primary.opacity(style.requestCard.card.hairlineOpacity)).frame(width: 1).accessibilityHidden(true)
                QuestionPreviewPane(options: options, shown: shownPreview).frame(width: column)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                rows
                PendingCardHairline()
                QuestionPreviewPane(options: options, shown: shownPreview)
            }
        }
    }
}
