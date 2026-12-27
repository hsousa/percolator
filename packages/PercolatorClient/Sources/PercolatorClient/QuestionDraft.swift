import PercolatorProtocol

/// The person's in-progress answers to an `AskUserQuestion` request: which question the card shows, the chosen
/// options, the typed answer ("Other") and the notes per question. Pure, so paging, previews and answer building are
/// unit-tested. Kept by `AgentSession` per pending request (#594) so it outlives the card's view.
public struct QuestionDraft: Equatable, Sendable {
    /// What the agent reads for a skipped question: its answer beside answered ones, else the denial's message.
    public static let skipMessage = "The user skipped this question"
    /// Every question skipped: the request is denied.
    public static let skipDecision = PermissionDecision.deny(message: skipMessage)

    public let questions: [UserQuestion]
    public private(set) var page = 0
    private(set) var selections: [Int: Set<Int>] = [:]
    private(set) var other: [Int: String] = [:]
    private(set) var notes: [Int: String] = [:]
    private(set) var otherChosen: Set<Int> = []
    private(set) var notesOpen: Set<Int> = []
    private(set) var skipped: Set<Int> = []

    public init(questions: [UserQuestion]) { self.questions = questions }

    // MARK: Paging

    public var isFirst: Bool { page == 0 }
    public var isLast: Bool { page >= questions.count - 1 }
    /// "1 of 2"; nil for a single question.
    public var progress: String? { questions.count > 1 ? "\(page + 1) of \(questions.count)" : nil }

    public mutating func next() { if !isLast { page += 1 } }
    public mutating func previous() { if !isFirst { page -= 1 } }
    /// A tab chosen directly (#939); out of range changes nothing.
    public mutating func show(page: Int) { if questions.indices.contains(page) { self.page = page } }

    // MARK: Skipping

    public func isSkipped(question: Int) -> Bool { skipped.contains(question) }

    /// Skips the shown question only: its choice goes (the note and Other's text stay; answering it again unskips it) and
    /// the next question shows, from the last one the first still open. True when none is left: the card submits.
    public mutating func skip() -> Bool {
        guard questions.indices.contains(page) else { return false }
        selections[page] = nil
        otherChosen.remove(page)
        skipped.insert(page)
        if !isLast {
            next()
            return false
        }
        guard let open = questions.indices.first(where: { !isSettled(question: $0) }) else { return true }
        page = open
        return false
    }

    // MARK: Other and notes (#939)

    /// Other is chosen: its row is a text field. On a single-select question it stands for the answer; on multi-select it
    /// is one more box (its text counts only while ticked).
    public func isOtherChosen(question: Int) -> Bool { otherChosen.contains(question) }

    /// Picks Other (a click or its digit): a single choice drops the chosen option; multi-select toggles it.
    public mutating func pickOther(question: Int) {
        guard questions.indices.contains(question) else { return }
        skipped.remove(question)
        if questions[question].multiSelect {
            if otherChosen.remove(question) == nil { otherChosen.insert(question) }
        } else {
            otherChosen.insert(question)
            selections[question] = []
        }
    }

    /// The note's section shows: opened by "Add note", or holding text (a draft from another window).
    public func showsNotes(question: Int) -> Bool { notesOpen.contains(question) || !(notes[question] ?? "").isEmpty }
    public mutating func openNotes(question: Int) {
        if questions.indices.contains(question) { notesOpen.insert(question) }
    }

    /// The note's ×: closed, its text gone.
    public mutating func removeNotes(question: Int) {
        notesOpen.remove(question)
        notes[question] = nil
    }

    // MARK: Answers

    public func isSelected(option: Int, question: Int) -> Bool { selections[question]?.contains(option) ?? false }

    public func otherText(question: Int) -> String { other[question] ?? "" }

    public func notesText(question: Int) -> String { notes[question] ?? "" }

    public func isAnswered(question: Int) -> Bool {
        !(selections[question] ?? []).isEmpty || (otherChosen.contains(question) && !trimmedOther(question).isEmpty)
    }

    /// Answered or skipped: nothing more is needed from the person.
    public func isSettled(question: Int) -> Bool { isSkipped(question: question) || isAnswered(question: question) }

    public var currentSettled: Bool { isSettled(question: page) }

    public var isComplete: Bool { !questions.isEmpty && questions.indices.allSatisfy(isSettled(question:)) }

    /// Picks or unpicks an option. A single-select question keeps one option, and choosing it drops the "Other" text.
    public mutating func toggle(option: Int, question: Int) {
        guard questions.indices.contains(question), questions[question].options.indices.contains(option) else { return }
        skipped.remove(question)
        var chosen = selections[question] ?? []
        if questions[question].multiSelect {
            if !chosen.insert(option).inserted { chosen.remove(option) }
        } else {
            let wasChosen = chosen.contains(option)
            chosen = wasChosen ? [] : [option]
            if !wasChosen {
                other[question] = nil
                otherChosen.remove(question)
            }
        }
        selections[question] = chosen
    }

    /// A digit key: picks the option on a single-select question (choosing it again keeps it), toggles it on multi-select.
    public mutating func pick(option: Int, question: Int) {
        guard questions.indices.contains(question), questions[question].options.indices.contains(option) else { return }
        if questions[question].multiSelect || !isSelected(option: option, question: question) { toggle(option: option, question: question) }
    }

    /// Sets the "Other" text. On a single-select question a non-blank text replaces the chosen option.
    public mutating func setOther(_ text: String, question: Int) {
        guard questions.indices.contains(question) else { return }
        let changed = (other[question] ?? "") != text
        other[question] = text.isEmpty ? nil : text
        // Typing in Other chooses it (the field is its row); its unchanged text written back (the field going away after
        // the mark unticked it) is no typing.
        if changed, !text.isEmpty {
            otherChosen.insert(question)
            skipped.remove(question)
        }
        if !questions[question].multiSelect, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            selections[question] = []
        }
    }

    /// Sets a question's notes (sent beside the answer; never an answer by themselves).
    public mutating func setNotes(_ text: String, question: Int) {
        guard questions.indices.contains(question) else { return }
        notes[question] = text.isEmpty ? nil : text
    }

    /// One answer per question, in question order: chosen labels in option order, then the typed answer; trimmed notes;
    /// the chosen option's preview on a single-select question. A skipped one answers `skipMessage`; all skipped = denied.
    public func decision() -> PermissionDecision? {
        guard isComplete else { return nil }
        if questions.indices.allSatisfy(isSkipped(question:)) { return Self.skipDecision }
        return .answers(questions.enumerated().map { index, question in
            var parts = (selections[index] ?? []).sorted().compactMap { question.options.indices.contains($0) ? question.options[$0].label : nil }
            let extra = otherChosen.contains(index) ? trimmed(other[index]) : ""
            if !extra.isEmpty { parts.append(extra) }
            if isSkipped(question: index) { parts = [Self.skipMessage] }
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
    public func hasPreviews(question: Int) -> Bool {
        questions.indices.contains(question) && questions[question].options.contains { $0.preview != nil }
    }

    /// What the preview pane shows: the highlighted (hovered) option's preview, else the chosen one's.
    public func preview(question: Int, highlighted: Int?) -> String? {
        shownPreviewOption(question: question, highlighted: highlighted).flatMap { questions[question].options[$0].preview }
    }

    /// The option whose preview the pane shows: the highlighted one when it has a preview, else a single-select
    /// question's chosen one (none for multi-select, a typed answer or nothing chosen).
    public func shownPreviewOption(question: Int, highlighted: Int?) -> Int? {
        guard questions.indices.contains(question) else { return nil }
        let options = questions[question].options
        if let highlighted, options.indices.contains(highlighted), options[highlighted].preview != nil { return highlighted }
        guard !questions[question].multiSelect, let chosen = selections[question]?.first,
              options.indices.contains(chosen), options[chosen].preview != nil else { return nil }
        return chosen
    }
}
