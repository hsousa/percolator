import PercolatorProtocol

/// The person's in-progress answers to an `AskUserQuestion` request: which question the card shows, the chosen
/// options, the typed answer ("Other") and the notes per question. Pure, so paging, previews and answer building are
/// unit-tested.
struct QuestionDraft: Equatable {
    static let skipDecision = PermissionDecision.deny(message: "The user skipped this question")
    private static let recommendedSuffix = " (Recommended)"

    let questions: [UserQuestion]
    private(set) var page = 0
    private(set) var selections: [Int: Set<Int>] = [:]
    private(set) var other: [Int: String] = [:]
    private(set) var notes: [Int: String] = [:]

    init(questions: [UserQuestion]) { self.questions = questions }

    // MARK: Paging

    var isFirst: Bool { page == 0 }
    var isLast: Bool { page >= questions.count - 1 }
    /// "1 of 2"; nil for a single question.
    var progress: String? { questions.count > 1 ? "\(page + 1) of \(questions.count)" : nil }

    mutating func next() { if !isLast { page += 1 } }
    mutating func previous() { if !isFirst { page -= 1 } }

    // MARK: Answers

    func isSelected(option: Int, question: Int) -> Bool { selections[question]?.contains(option) ?? false }

    func otherText(question: Int) -> String { other[question] ?? "" }

    func notesText(question: Int) -> String { notes[question] ?? "" }

    func isAnswered(question: Int) -> Bool {
        !(selections[question] ?? []).isEmpty || !trimmedOther(question).isEmpty
    }

    var currentAnswered: Bool { isAnswered(question: page) }

    var isComplete: Bool { !questions.isEmpty && questions.indices.allSatisfy(isAnswered(question:)) }

    /// Picks or unpicks an option. A single-select question keeps one option, and choosing it drops the "Other" text.
    mutating func toggle(option: Int, question: Int) {
        guard questions.indices.contains(question), questions[question].options.indices.contains(option) else { return }
        var chosen = selections[question] ?? []
        if questions[question].multiSelect {
            if !chosen.insert(option).inserted { chosen.remove(option) }
        } else {
            let wasChosen = chosen.contains(option)
            chosen = wasChosen ? [] : [option]
            if !wasChosen { other[question] = nil }
        }
        selections[question] = chosen
    }

    /// A digit key: picks the option on a single-select question (choosing it again keeps it), toggles it on multi-select.
    mutating func pick(option: Int, question: Int) {
        guard questions.indices.contains(question), questions[question].options.indices.contains(option) else { return }
        if questions[question].multiSelect || !isSelected(option: option, question: question) { toggle(option: option, question: question) }
    }

    /// Sets the "Other" text. On a single-select question a non-blank text replaces the chosen option.
    mutating func setOther(_ text: String, question: Int) {
        guard questions.indices.contains(question) else { return }
        other[question] = text.isEmpty ? nil : text
        if !questions[question].multiSelect, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            selections[question] = []
        }
    }

    /// Sets a question's notes (sent beside the answer; never an answer by themselves).
    mutating func setNotes(_ text: String, question: Int) {
        guard questions.indices.contains(question) else { return }
        notes[question] = text.isEmpty ? nil : text
    }

    /// One answer per question, in question order: chosen labels in option order, then the typed answer; trimmed notes;
    /// the chosen option's preview on a single-select question.
    func decision() -> PermissionDecision? {
        guard isComplete else { return nil }
        return .answers(questions.enumerated().map { index, question in
            var parts = (selections[index] ?? []).sorted().compactMap { question.options.indices.contains($0) ? question.options[$0].label : nil }
            let extra = trimmed(other[index])
            if !extra.isEmpty { parts.append(extra) }
            let note = trimmed(notes[index])
            return QuestionAnswer(
                question: question.question, answer: parts.joined(separator: ", "), notes: note.isEmpty ? nil : note,
                preview: preview(question: index, highlighted: nil)
            )
        })
    }

    private func trimmed(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func trimmedOther(_ question: Int) -> String { trimmed(other[question]) }

    // MARK: Previews

    /// Whether the card gives this question a preview pane: some option has a preview.
    func hasPreviews(question: Int) -> Bool {
        questions.indices.contains(question) && questions[question].options.contains { $0.preview != nil }
    }

    /// What the preview pane shows: the highlighted (hovered) option's preview, else the chosen one's.
    func preview(question: Int, highlighted: Int?) -> String? {
        shownPreviewOption(question: question, highlighted: highlighted).flatMap { questions[question].options[$0].preview }
    }

    /// The option whose preview the pane shows: the highlighted one when it has a preview, else a single-select
    /// question's chosen one (none for multi-select, a typed answer or nothing chosen).
    func shownPreviewOption(question: Int, highlighted: Int?) -> Int? {
        guard questions.indices.contains(question) else { return nil }
        let options = questions[question].options
        if let highlighted, options.indices.contains(highlighted), options[highlighted].preview != nil { return highlighted }
        guard !questions[question].multiSelect, let chosen = selections[question]?.first,
              options.indices.contains(chosen), options[chosen].preview != nil else { return nil }
        return chosen
    }

    /// Narrowest card content width that puts the preview pane beside the options; narrower, it stacks below them.
    static let previewBesideMinWidth = 560.0

    static func previewBeside(width: Double) -> Bool { width >= previewBesideMinWidth }

    /// The text the pane draws: a preview wrapped in one code fence (```lang … ```) loses the fence lines.
    static func previewText(_ preview: String) -> String {
        var lines = preview.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.count >= 2, lines[0].hasPrefix("```"), lines[lines.count - 1] == "```" else { return preview }
        return lines.dropFirst().dropLast().joined(separator: "\n")
    }

    /// The bare key that picks an option: "1"…"9" for the first nine, none past them.
    static func digitKey(option: Int) -> Character? {
        (0..<9).contains(option) ? Character(String(option + 1)) : nil
    }

    // MARK: Labels

    /// Claude marks the option it suggests by ending its label with "(Recommended)".
    static func isRecommended(_ label: String) -> Bool { label.hasSuffix(recommendedSuffix) }

    static func displayLabel(_ label: String) -> String {
        isRecommended(label) ? String(label.dropLast(recommendedSuffix.count)) : label
    }
}
