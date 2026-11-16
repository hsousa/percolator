import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// `AskUserQuestion`: one card, one question at a time ("1 of N" with prev/next), options with their descriptions,
/// the recommended one marked, a preview pane when options carry previews (beside the options in a wide column, below
/// them otherwise; the last hovered option's preview, else the chosen one's), a typed-answer field, a notes field and Skip.
/// Answers are kept while paging and while the card is rebuilt (the draft is the session's, #594).
/// Keys: digits pick, ↩ = Next/Submit everywhere (⌥↩ is a newline in Notes), ⌘↩ too.
/// Card keys are window shortcuts (`keyboardShortcut`, like `ApprovalBlock`), not `onKeyPress` on a focusable card: in
/// the agent surface the card never took focus, not even from a click (VM runs, #407).
struct QuestionBlock: View {
    private enum Field: Hashable { case other, notes }

    let request: PermissionRequest
    let isResponding: Bool
    let bindsShortcuts: Bool
    /// The tallest the question body (text, options, preview, fields) may be before it scrolls; header and footer stay put.
    let bodyMaxHeight: Double?
    let respond: (PermissionDecision) -> Void
    /// The answers so far: the agent's `AgentSession.questionDrafts` entry, so they outlive this view (#594).
    @Binding private var draft: QuestionDraft
    /// The option last under the pointer, whose preview the pane shows. Kept while the pointer moves on inside the card
    /// (into the pane to scroll or copy it); cleared when it leaves the card or an option is picked.
    @State private var hovered: Int?
    @State private var width = 0.0
    @FocusState private var focus: Field?

    init(
        request: PermissionRequest, draft: Binding<QuestionDraft>, isResponding: Bool, bindsShortcuts: Bool,
        bodyMaxHeight: Double? = nil, respond: @escaping (PermissionDecision) -> Void
    ) {
        self.request = request
        _draft = draft
        self.isResponding = isResponding
        self.bindsShortcuts = bindsShortcuts
        self.bodyMaxHeight = bodyMaxHeight
        self.respond = respond
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(alignment: .top, spacing: Spacing.l) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.statusWaiting).font(.title3)
                    .accessibilityLabel(Text("Needs your input", bundle: .module))
                VStack(alignment: .leading, spacing: Spacing.m) {
                    header
                    if draft.questions.indices.contains(draft.page) {
                        CappedScroll(maxHeight: bodyMaxHeight) {
                            questionView(draft.questions[draft.page], index: draft.page)
                                // The width inside the scroller (less an always-shown scroll bar), whatever the content asks.
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
                        }
                    }
                    footer
                }
            }
            .padding(.vertical, Spacing.l)
            Divider()
        }
        .onHover { inside in if !inside { hovered = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("question-card")
    }

    /// Bare digits and ↩ belong to the card only while it binds shortcuts and neither of its fields is being typed in
    /// (there ↩ submits through `onSubmit` and digits are text).
    private var cardKeys: Bool { bindsShortcuts && focus == nil && !isResponding }

    private var header: some View {
        HStack {
            Text("Needs your input", bundle: .module).font(TranscriptType.metadata).foregroundStyle(.secondary)
            Spacer()
            if let progress = draft.progress {
                Button { page { $0.previous() } } label: { Image(systemName: "chevron.left") }
                    .disabled(draft.isFirst).accessibilityLabel(Text("Previous question", bundle: .module))
                    .help(Text("Previous question", bundle: .module))
                    .accessibilityIdentifier("question-previous")
                Text(verbatim: progress).font(TranscriptType.metadata).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityIdentifier("question-progress")
                Button { page { $0.next() } } label: { Image(systemName: "chevron.right") }
                    .disabled(draft.isLast || !draft.currentAnswered).accessibilityLabel(Text("Next question", bundle: .module))
                    .help(Text("Next question", bundle: .module))
                    .accessibilityIdentifier("question-forward")
            }
        }
        .buttonStyle(.borderless)
    }

    private func questionView(_ question: UserQuestion, index: Int) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            // Never truncated (#583): a long question wraps in full and the body scrolls instead.
            if let header = question.header {
                InlineMarkdownText(header).font(TranscriptType.metadata).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            InlineMarkdownText(question.question).font(TranscriptType.prose.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("question-text-\(index)")
            if draft.hasPreviews(question: index) {
                if QuestionDraft.previewBeside(width: width) {
                    // Two fixed halves: a wide preview must not squeeze the options (their text would truncate).
                    let column = max((width - Spacing.l) / 2, 0)
                    HStack(alignment: .top, spacing: Spacing.l) {
                        options(question, index: index).frame(width: column, alignment: .leading)
                        previewPane(question, index: index).frame(width: column, alignment: .leading)
                    }
                } else {
                    options(question, index: index)
                    previewPane(question, index: index)
                }
            } else {
                options(question, index: index)
            }
            fields(index)
        }
        // A fresh view per question so the text fields, hover and focus don't carry over between pages.
        .id(index)
    }

    private func options(_ question: UserQuestion, index: Int) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                optionRow(option, question: index, option: optionIndex, multi: question.multiSelect)
            }
        }
    }

    /// Every option's preview is laid out, stacked, and only the shown one is visible: the pane is always as big as the
    /// largest preview, so hovering from option to option never resizes the card (nor moves what is around it).
    private func previewPane(_ question: UserQuestion, index: Int) -> some View {
        let preview = draft.preview(question: index, highlighted: hovered)
        let shown = draft.shownPreviewOption(question: index, highlighted: hovered)
        let placeholder = Text("Hover or pick an option to see its preview", bundle: .module)
        return ZStack(alignment: .topLeading) {
            placeholder
                .font(TranscriptType.metadata).foregroundStyle(.secondary)
                .padding(Spacing.m)
                .opacity(shown == nil ? 1 : 0)
            ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                if let text = option.preview {
                    QuestionPreviewBox(preview: text, framed: false)
                        .opacity(optionIndex == shown ? 1 : 0)
                        .allowsHitTesting(optionIndex == shown)
                        .zIndex(optionIndex == shown ? 1 : 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
        // One element whose label is what the pane shows (selectable preview text would expose it as a value instead).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(preview.map { Text(verbatim: QuestionDraft.previewText($0)) } ?? placeholder)
        .accessibilityIdentifier("question-preview")
    }

    private func fields(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                Image(systemName: "pencil").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(text: otherBinding(index), prompt: Text("Type your own answer", bundle: .module)) {
                    Text("Your own answer", bundle: .module)
                }
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .other)
                .onSubmit { advance() }
                .accessibilityIdentifier("question-other-\(index)")
            }
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                Image(systemName: "note.text").foregroundStyle(.secondary).accessibilityHidden(true)
                // Vertical: ↩ submits (`onSubmit`), ⌥↩ inserts a newline (the field editor's own behaviour).
                TextField(text: notesBinding(index), prompt: Text("Notes (optional)", bundle: .module), axis: .vertical) {
                    Text("Notes", bundle: .module)
                }
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .notes)
                .onSubmit { advance() }
                .accessibilityIdentifier("question-notes-\(index)")
            }
        }
    }

    private func optionRow(_ option: QuestionOption, question: Int, option optionIndex: Int, multi: Bool) -> some View {
        let selected = draft.isSelected(option: optionIndex, question: question)
        // Click and digit both pick: a single choice is never cleared by its own key or a second click.
        return Button {
            draft.pick(option: optionIndex, question: question)
            hovered = nil
        } label: {
            HStack(alignment: .top, spacing: Spacing.s) {
                Image(systemName: symbol(selected: selected, multi: multi))
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Spacing.s) {
                        InlineMarkdownText(QuestionDraft.displayLabel(option.label)).font(TranscriptType.prose)
                        if QuestionDraft.isRecommended(option.label) {
                            Text("Recommended", bundle: .module).font(TranscriptType.metadata).foregroundStyle(.tint)
                        }
                    }
                    if let detail = option.description, !detail.isEmpty {
                        InlineMarkdownText(detail).font(TranscriptType.metadata).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(cardKeys ? QuestionDraft.digitKey(option: optionIndex).map { KeyboardShortcut(KeyEquivalent($0), modifiers: []) } : nil)
        .onHover { inside in if inside { hovered = optionIndex } }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("question-option-\(question)-\(optionIndex)")
    }

    private var footer: some View {
        HStack {
            Button { respond(QuestionDraft.skipDecision) } label: { Text("Skip", bundle: .module) }
                .accessibilityIdentifier("question-skip")
            Spacer()
            Button { advance() } label: { Text(draft.isLast ? "Submit" : "Next", bundle: .module) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(bindsShortcuts ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .disabled(!canAdvance)
                .accessibilityIdentifier(draft.isLast ? "question-submit" : "question-next")
                // A button takes one shortcut: bare ↩ (outside the fields) rides on an invisible twin.
                .background {
                    Button { advance() } label: { EmptyView() }
                        .keyboardShortcut(cardKeys ? KeyboardShortcut(.return, modifiers: []) : nil)
                        .disabled(!canAdvance)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
        .disabled(isResponding)
    }

    private var canAdvance: Bool {
        !isResponding && draft.currentAnswered && (!draft.isLast || draft.isComplete)
    }

    private func advance() {
        guard canAdvance else { return }
        if draft.isLast {
            if let decision = draft.decision() { respond(decision) }
        } else {
            page { $0.next() }
        }
    }

    /// Moves to another question; typing focus leaves the fields so digits and ↩ belong to the card again.
    private func page(_ move: (inout QuestionDraft) -> Void) {
        move(&draft)
        hovered = nil
        focus = nil
    }

    private func otherBinding(_ question: Int) -> Binding<String> {
        Binding(get: { draft.otherText(question: question) }, set: { draft.setOther($0, question: question) })
    }

    private func notesBinding(_ question: Int) -> Binding<String> {
        Binding(get: { draft.notesText(question: question) }, set: { draft.setNotes($0, question: question) })
    }

    private func symbol(selected: Bool, multi: Bool) -> String {
        switch (multi, selected) {
        case (true, true): "checkmark.square.fill"
        case (true, false): "square"
        case (false, true): "largecircle.fill.circle"
        case (false, false): "circle"
        }
    }
}
