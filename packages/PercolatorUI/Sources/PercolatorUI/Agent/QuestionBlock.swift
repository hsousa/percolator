import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// `AskUserQuestion` (#939): the waiting chip over a card (`PendingCard`): tabs when there are several questions (✓ once
/// answered), a header band with the question in full, option rows (radio or check, "Recommended" pill, description),
/// Other as the last row (a text field once picked), a preview pane when options carry previews (beside the options in a
/// wide column, below them otherwise; the hovered option's, else the chosen one's), a note behind "Add note", and a footer
/// with Skip and Next/Submit. Answers outlive the view (the draft is the session's, #594).
/// Keys: digits pick (Other's digit too), ↩ = Next/Submit outside the fields, ⌘↩ everywhere. Digit keycaps show on the
/// hovered row only while the card has the keys. Card keys are window shortcuts (`keyboardShortcut`) on hidden twins, not
/// `onKeyPress` on a focusable card: in the agent surface the card never took focus, not even from a click (VM runs, #407).
/// A digit or bare ↩ (a field's ↩ untyped) acts only after `QuestionKeyGate`'s quiet (#848); clicks never wait. While
/// the card has the keys its buttons stay out of key focus (Full Keyboard Access: Tab then Space would answer early).
struct QuestionBlock: View {
    private enum Field: Hashable { case other, notes }

    let request: PermissionRequest
    let isResponding: Bool
    let bindsShortcuts: Bool
    /// The tallest the question body (options, preview, fields) may be before it scrolls; nil = never (in the transcript).
    let bodyMaxHeight: Double?
    let respond: (PermissionDecision) -> Void
    /// The answers so far: the agent's `AgentSession.questionDrafts` entry, so they outlive this view (#594).
    @Binding private var draft: QuestionDraft
    /// The option whose preview the pane shows and the row under the pointer (its keycap shows): `QuestionHover`.
    @State private var hover = QuestionHover()
    /// Set by the Mac transcript (#770): the pointer comes from its table, not `onHover`; rows report their frames.
    @Environment(\.questionPointer) private var questionPointer
    @State private var rowFrames: [Int: CGRect] = [:]
    @State private var cardFrame = CGRect.zero
    @State private var width = 0.0
    @State private var gate = QuestionKeyGate()
    /// Text was typed in the focused field since it took the keyboard: its ↩ is never withheld.
    @State private var typedInField = false
    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        VStack(alignment: .leading, spacing: 10) {
            PendingChip()
            PendingCard {
                if draft.questions.indices.contains(draft.page) {
                    let question = draft.questions[draft.page]
                    if draft.questions.count > 1 {
                        QuestionTabs(questions: draft.questions, current: draft.page,
                                     isAnswered: { draft.isAnswered(question: $0) },
                                     choose: { index in page { $0.show(page: index) } })
                        PendingCardHeader(eyebrow: nil, text: question.question, textID: "question-text-\(draft.page)", filled: false)
                    } else {
                        PendingCardHeader(eyebrow: question.header, text: question.question, textID: "question-text-\(draft.page)")
                    }
                    PendingCardHairline()
                    CappedScroll(maxHeight: bodyMaxHeight) {
                        questionBody(question, index: draft.page)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
                    }
                }
                footer
            }
            .background(.background, in: .rect(cornerRadius: PendingCardStyle.cornerRadius))
        }
        .onHover { inside in if !inside, questionPointer == nil { hover.leftCard() } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(QuestionPointer.space)) } action: { cardFrame = $0; followPointer() }
        .onChange(of: questionPointer?.location) { followPointer() }
        #if os(macOS)
        .background {
            QuestionKeyMonitor(gate: gate, isActive: bindsShortcuts && !isResponding, cardFieldFocused: focus != nil)
        }
        #endif
        .onAppear { gate.restart() }
        .onChange(of: cardKeys) { _, has in if has { gate.tookKeys() } }
        .onChange(of: focus) { typedInField = false }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("question-card")
    }

    /// Bare digits and ↩ belong to the card only while it binds shortcuts and neither of its fields is being typed in
    /// (there ↩ submits through `onSubmit` and digits are text).
    private var cardKeys: Bool { bindsShortcuts && focus == nil && !isResponding }

    private func questionBody(_ question: UserQuestion, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            QuestionOptionsLayout(
                width: width, hasPreviews: draft.hasPreviews(question: index), options: question.options,
                shownPreview: draft.shownPreviewOption(question: index, highlighted: hover.hovered)
            ) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                    if optionIndex > 0 { PendingCardHairline() }
                    optionRow(option, question: index, option: optionIndex, of: question.options.count, multi: question.multiSelect)
                }
                if !question.options.isEmpty { PendingCardHairline() }
                otherRow(question, index: index)
            }
            if draft.showsNotes(question: index) {
                notesSection(index)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background { digitShortcuts(question, index: index) }
        // A fresh view per question so the fields, hover and focus don't carry over between tabs.
        .id(index)
    }

    private func keycap(row: Int) -> String? {
        QuestionDraft.digitKey(option: row).map { String($0) }
    }

    private func showsKeycap(row: Int) -> Bool { cardKeys && hover.pointer == row }

    /// The digits, on invisible twins so a click never waits for the quiet: each acts only when the gate lets it.
    @ViewBuilder
    private func digitShortcuts(_ question: UserQuestion, index: Int) -> some View {
        if cardKeys {
            ForEach(0...question.options.count, id: \.self) { row in
                if let key = QuestionDraft.digitKey(option: row), let action = digitAction(row: row, question: question, index: index) {
                    Button { if gate.mayAct() { action() } } label: { EmptyView() }
                        .keyboardShortcut(KeyboardShortcut(KeyEquivalent(key), modifiers: []))
                        .focusable(false)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    /// What a row's digit does: as its click. A chosen single-select Other has none (its field is the row).
    private func digitAction(row: Int, question: UserQuestion, index: Int) -> (() -> Void)? {
        if row < question.options.count { return { pick(option: row, question: index, multi: question.multiSelect) } }
        guard draft.isOtherChosen(question: index) else { return { pickOther(index) } }
        return question.multiSelect ? { withToggle { draft.pickOther(question: index) } } : nil
    }

    private func pick(option: Int, question: Int, multi: Bool) {
        draft.pick(option: option, question: question)
        if !multi { hover.hovered = nil }  // multi-select has no chosen preview to fall back to
        if !multi { focus = nil }
    }

    private func optionRow(_ option: QuestionOption, question: Int, option optionIndex: Int, of count: Int, multi: Bool) -> some View {
        let selected = draft.isSelected(option: optionIndex, question: question)
        // Click and digit both pick: a single choice is never cleared by its own key or a second click.
        return Button {
            pick(option: optionIndex, question: question, multi: multi)
        } label: {
            QuestionOptionRowContent(option: option, selected: selected, multi: multi, keycap: keycap(row: optionIndex),
                                     showsKeycap: showsKeycap(row: optionIndex))
                .background(hover.pointer == optionIndex ? PendingCardStyle.hover : .clear)
        }
        .buttonStyle(.plain)
        .focusable(!cardKeys, interactions: .activate)
        .onHover { inside in hovered(inside, row: optionIndex, of: count) }
        .modifier(RowFrame(row: optionIndex, frames: $rowFrames, changed: followPointer))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("question-option-\(question)-\(optionIndex)")
    }

    /// Other, the last row: its label until picked, then a text field in place (picked by a click, its digit, or typing).
    @ViewBuilder
    private func otherRow(_ question: UserQuestion, index: Int) -> some View {
        let row = question.options.count
        let chosen = draft.isOtherChosen(question: index)
        if chosen {
            QuestionOptionRowContent(selected: true, multi: question.multiSelect) {
                TextField(text: otherBinding(index), prompt: Text("Type your answer…", bundle: .module)) {
                    Text("Your own answer", bundle: .module)
                }
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .other)
                .onSubmit(submitField)
                .accessibilityIdentifier("question-other-\(index)")
            }
            .overlay(alignment: .topLeading) {
                // The mark stays a control: on multi-select it unticks Other, keeping the text for later.
                if question.multiSelect {
                    Button { withToggle { draft.pickOther(question: index) } } label: { Color.clear.frame(width: 20, height: 20).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .focusable(!cardKeys, interactions: .activate)
                        // The element is the mark itself (its frame is where a click lands), then placed over it.
                        .accessibilityLabel(Text("Other", bundle: .module))
                        .accessibilityIdentifier("question-other-row-\(index)")
                        .padding(.leading, PendingCardStyle.horizontalPadding)
                        .padding(.top, PendingCardStyle.rowVerticalPadding + 1)
                }
            }
            .transition(.opacity)
        } else {
            Button { pickOther(index) } label: {
                QuestionOptionRowContent(selected: false, multi: question.multiSelect, keycap: keycap(row: row),
                                         showsKeycap: showsKeycap(row: row)) {
                    Text("Other", bundle: .module).font(TranscriptType.prose)
                }
                .background(hover.pointer == row ? PendingCardStyle.hover : .clear)
            }
            .buttonStyle(.plain)
            .focusable(!cardKeys, interactions: .activate)
            .onHover { inside in hovered(inside, row: row, of: row) }
            .modifier(RowFrame(row: row, frames: $rowFrames, changed: followPointer))
            .accessibilityIdentifier("question-other-row-\(index)")
        }
    }

    private func pickOther(_ index: Int) {
        withToggle { draft.pickOther(question: index) }
        if !(draft.questions.indices.contains(index) && draft.questions[index].multiSelect) { hover.hovered = nil }
        if draft.isOtherChosen(question: index) { focusSoon(.other) }
    }

    private func notesSection(_ index: Int) -> some View {
        VStack(spacing: 0) {
            PendingCardHairline()
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "note.text").foregroundStyle(.tertiary).frame(width: 20).padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    HStack {
                        Text("Note", bundle: .module).textCase(.uppercase)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button { withToggle { draft.removeNotes(question: index) }; focus = nil } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help(Text("Remove note", bundle: .module))
                        .accessibilityLabel(Text("Remove note", bundle: .module))
                        .accessibilityIdentifier("question-remove-note-\(index)")
                    }
                    // Vertical: ↩ submits (`onSubmit`), ⌥↩ inserts a newline (the field editor's own behaviour).
                    TextField(text: notesBinding(index), prompt: Text("A note for the agent", bundle: .module), axis: .vertical) {
                        Text("Note", bundle: .module)
                    }
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .notes)
                    .onSubmit(submitField)
                    .accessibilityIdentifier("question-notes-\(index)")
                }
            }
            .padding(.horizontal, PendingCardStyle.horizontalPadding)
            .padding(.vertical, PendingCardStyle.rowVerticalPadding)
        }
    }

    private var footer: some View {
        PendingCardFooter {
            if !draft.showsNotes(question: draft.page) {
                Button {
                    withToggle { draft.openNotes(question: draft.page) }
                    focusSoon(.notes)
                } label: {
                    Label { Text("Add note", bundle: .module) } icon: { Image(systemName: "plus") }
                        .font(.body)
                        .foregroundStyle(.tint)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("question-add-note")
            }
        } trailing: {
            Button { respond(QuestionDraft.skipDecision) } label: {
                PendingCardButtonLabel(title: Text("Skip", bundle: .module))
            }
            .buttonStyle(PendingCardButtonStyle())
            .focusable(!cardKeys, interactions: .activate)
            .accessibilityIdentifier("question-skip")
            Button { advance() } label: {
                PendingCardButtonLabel(title: Text(draft.isLast ? "Submit" : "Next", bundle: .module),
                                       keys: bindsShortcuts ? ["⌘", "↩"] : [], onAccent: true)
            }
            .buttonStyle(PendingCardButtonStyle(prominent: true))
            .focusable(!cardKeys, interactions: .activate)
            .keyboardShortcut(bindsShortcuts ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .disabled(!canAdvance)
            .accessibilityIdentifier(draft.isLast ? "question-submit" : "question-next")
            // A button takes one shortcut: bare ↩ (outside the fields) rides on an invisible twin.
            .background {
                Button { if gate.mayAct() { advance() } } label: { EmptyView() }
                    .keyboardShortcut(cardKeys ? KeyboardShortcut(.return, modifiers: []) : nil)
                    .focusable(false)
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

    /// ↩ in a field: withheld only while nothing was typed there since it took the keyboard and the card isn't quiet.
    private func submitField() {
        if gate.fieldReturnActs(typedSinceFocus: typedInField) { advance() }
    }

    /// Moves to another question; typing focus leaves the fields so digits and ↩ belong to the card again.
    private func page(_ move: (inout QuestionDraft) -> Void) {
        move(&draft)
        hover = QuestionHover()
        rowFrames = [:]
        focus = nil
    }

    /// SwiftUI's hover over row `row` (of `count` options): only where no `QuestionPointer` drives it.
    private func hovered(_ inside: Bool, row: Int, of count: Int) {
        guard questionPointer == nil else { return }
        if inside { hover.entered(row: row, optionCount: count) } else { hover.exited(row: row) }
    }

    /// The Mac transcript's pointer over the rows as laid out now (asked again when a row or the card moves under it).
    private func followPointer() {
        guard let questionPointer, draft.questions.indices.contains(draft.page) else { return }
        hover.point(at: questionPointer.location, rows: rowFrames, card: cardFrame,
                    optionCount: draft.questions[draft.page].options.count)
    }

    private func withToggle(_ change: () -> Void) {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { change() }
    }

    /// Focuses a field that this change shows: it exists only on the next pass.
    private func focusSoon(_ field: Field) {
        Task { @MainActor in focus = field }
    }

    private func otherBinding(_ question: Int) -> Binding<String> {
        Binding(get: { draft.otherText(question: question) }, set: { draft.setOther($0, question: question); typedInField = true })
    }

    private func notesBinding(_ question: Int) -> Binding<String> {
        Binding(get: { draft.notesText(question: question) }, set: { draft.setNotes($0, question: question); typedInField = true })
    }
}

/// A question row's frame in `QuestionPointer.space` (#770): what the Mac transcript's pointer is matched against.
/// Another question's rows replace them all (`page`).
private struct RowFrame: ViewModifier {
    let row: Int
    @Binding var frames: [Int: CGRect]
    let changed: () -> Void

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(QuestionPointer.space)) } action: {
                frames[row] = $0
                changed()
            }
    }
}
