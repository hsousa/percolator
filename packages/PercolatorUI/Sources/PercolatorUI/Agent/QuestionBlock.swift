import PercolatorProtocol
import SwiftUI

/// `AskUserQuestion`: one card, one question at a time ("1 of N" with prev/next), options with their descriptions,
/// the recommended one marked, an "Other" free-text row and Skip. Answers are kept while paging.
struct QuestionBlock: View {
    let request: PermissionRequest
    let isResponding: Bool
    let bindsShortcuts: Bool
    let respond: (PermissionDecision) -> Void
    @State private var draft: QuestionDraft
    @FocusState private var otherFocused: Bool
    @FocusState private var cardFocused: Bool

    init(request: PermissionRequest, isResponding: Bool, bindsShortcuts: Bool, respond: @escaping (PermissionDecision) -> Void) {
        self.request = request
        self.isResponding = isResponding
        self.bindsShortcuts = bindsShortcuts
        self.respond = respond
        _draft = State(initialValue: QuestionDraft(questions: request.questions ?? []))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(alignment: .top, spacing: Spacing.l) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.statusWaiting).font(.title3)
                    .accessibilityLabel(Text("Needs your input", bundle: .module))
                VStack(alignment: .leading, spacing: Spacing.m) {
                    header
                    if draft.questions.indices.contains(draft.page) { questionView(draft.questions[draft.page], index: draft.page) }
                    footer
                }
            }
            .padding(.vertical, Spacing.l)
            Divider()
        }
        .accessibilityElement(children: .contain)
        .focusable()
        .focused($cardFocused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in handle(press) }
        // The composer has just resigned focus for the oldest pending request (`PendingShortcuts`): take it so digits work.
        .onAppear { if bindsShortcuts { cardFocused = true } }
    }

    private var header: some View {
        HStack {
            Text("Needs your input", bundle: .module).font(.caption).foregroundStyle(.secondary)
            Spacer()
            if let progress = draft.progress {
                Button { draft.previous() } label: { Image(systemName: "chevron.left") }
                    .disabled(draft.isFirst).accessibilityLabel(Text("Previous question", bundle: .module))
                    .accessibilityIdentifier("question-previous")
                Text(verbatim: progress).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityIdentifier("question-progress")
                Button { draft.next() } label: { Image(systemName: "chevron.right") }
                    .disabled(draft.isLast || !draft.currentAnswered).accessibilityLabel(Text("Next question", bundle: .module))
                    .accessibilityIdentifier("question-forward")
            }
        }
        .buttonStyle(.borderless)
    }

    private func questionView(_ question: UserQuestion, index: Int) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let header = question.header { Text(verbatim: header).font(.caption).foregroundStyle(.secondary) }
            Text(verbatim: question.question).font(.headline)
            ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                optionRow(option, question: index, option: optionIndex, multi: question.multiSelect)
            }
            HStack(spacing: Spacing.s) {
                Image(systemName: "pencil").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(text: otherBinding(index), prompt: Text("Other…", bundle: .module)) { Text("Other", bundle: .module) }
                    .textFieldStyle(.roundedBorder)
                    .focused($otherFocused)
                    .onSubmit { advance() }
                    .accessibilityIdentifier("question-other-\(index)")
            }
        }
        // A fresh view per question so the text field and focus don't carry over between pages.
        .id(index)
    }

    private func optionRow(_ option: QuestionOption, question: Int, option optionIndex: Int, multi: Bool) -> some View {
        let selected = draft.isSelected(option: optionIndex, question: question)
        return Button { draft.toggle(option: optionIndex, question: question) } label: {
            HStack(alignment: .top, spacing: Spacing.s) {
                Image(systemName: symbol(selected: selected, multi: multi))
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Spacing.s) {
                        Text(verbatim: QuestionDraft.displayLabel(option.label))
                        if QuestionDraft.isRecommended(option.label) {
                            Text("Recommended", bundle: .module).font(.caption2).foregroundStyle(.tint)
                        }
                    }
                    if let detail = option.description, !detail.isEmpty {
                        Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            draft.next()
        }
    }

    /// Digits pick the nth option, up/down move a single-select choice; ignored while typing in "Other".
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard bindsShortcuts, !otherFocused, !isResponding, press.modifiers.isEmpty,
              draft.questions.indices.contains(draft.page) else { return .ignored }
        let question = draft.questions[draft.page]
        if let digit = press.characters.first?.wholeNumberValue, digit >= 1, digit <= question.options.count {
            draft.toggle(option: digit - 1, question: draft.page)
            return .handled
        }
        guard !question.multiSelect, press.key == .upArrow || press.key == .downArrow else { return .ignored }
        let current = (draft.selections[draft.page] ?? []).first
        let step = press.key == .downArrow ? 1 : -1
        let target = current.map { min(max($0 + step, 0), question.options.count - 1) } ?? (step > 0 ? 0 : question.options.count - 1)
        if current != target { draft.toggle(option: target, question: draft.page) }
        return .handled
    }

    private func otherBinding(_ question: Int) -> Binding<String> {
        Binding(get: { draft.otherText(question: question) }, set: { draft.setOther($0, question: question) })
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
