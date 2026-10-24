import PercolatorProtocol

/// The person's in-progress answers to an `AskUserQuestion` request: which question the card shows, the chosen
/// options and the free-text "Other" per question. Pure, so paging and answer building are unit-tested.
struct QuestionDraft: Equatable {
    static let skipDecision = PermissionDecision.deny(message: "The user skipped this question")
    private static let recommendedSuffix = " (Recommended)"

    let questions: [UserQuestion]
    private(set) var page = 0
    private(set) var selections: [Int: Set<Int>] = [:]
    private(set) var other: [Int: String] = [:]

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

    /// Sets the "Other" text. On a single-select question a non-blank text replaces the chosen option.
    mutating func setOther(_ text: String, question: Int) {
        guard questions.indices.contains(question) else { return }
        other[question] = text.isEmpty ? nil : text
        if !questions[question].multiSelect, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            selections[question] = []
        }
    }

    /// The answers keyed by question text: chosen labels in option order, then the "Other" text.
    func decision() -> PermissionDecision? {
        guard isComplete else { return nil }
        var answers: [String: String] = [:]
        for (index, question) in questions.enumerated() {
            var parts = (selections[index] ?? []).sorted().compactMap { question.options.indices.contains($0) ? question.options[$0].label : nil }
            let extra = trimmedOther(index)
            if !extra.isEmpty { parts.append(extra) }
            answers[question.question] = parts.joined(separator: ", ")
        }
        return .answer(answers)
    }

    private func trimmedOther(_ question: Int) -> String {
        (other[question] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Labels

    /// Claude marks the option it suggests by ending its label with "(Recommended)".
    static func isRecommended(_ label: String) -> Bool { label.hasSuffix(recommendedSuffix) }

    static func displayLabel(_ label: String) -> String {
        isRecommended(label) ? String(label.dropLast(recommendedSuffix.count)) : label
    }
}
