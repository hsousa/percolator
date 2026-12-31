import PercolatorProtocol

/// The person's in-progress answers to every pending `AskUserQuestion` request (#1703: one card for all of them, in the
/// order asked): which question the card shows, the chosen options, the typed answer ("Other") and the notes per
/// question. Pure, so paging, previews and answer building are unit-tested. Kept by `AgentSession` (#594) so it outlives
/// the card's view. Questions are addressed by their place in the card; `Key` names one across `reconciled(with:)`.
public struct QuestionDraft: Equatable, Sendable {
    /// What the agent reads for a skipped question: its answer beside answered ones, else the denial's message.
    public static let skipMessage = "The user skipped this question"
    /// Every question skipped: the request is denied.
    public static let skipDecision = PermissionDecision.deny(message: skipMessage)

    /// A question for as long as its request waits, wherever its tab is.
    public struct Key: Hashable, Sendable {
        public let requestID: String
        public let index: Int
    }

    private struct Entry: Equatable, Sendable {
        let key: Key
        let question: UserQuestion
        var selection: Set<Int> = []
        var other = ""
        var notes = ""
        var isOtherChosen = false
        var areNotesOpen = false
        var isSkipped = false
    }

    /// The card this draft belongs to: kept while any of its requests waits, new once none does (a fresh card).
    public let id: String
    private var entries: [Entry]
    public private(set) var page = 0

    /// One card asking every question of `requests`, in order; requests without questions are left out.
    public init(requests: [PermissionRequest]) {
        entries = requests.flatMap { request in
            (request.questions ?? []).enumerated().map { Entry(key: Key(requestID: request.id, index: $0), question: $1) }
        }
        id = entries.first?.key.requestID ?? ""
    }

    public init(questions: [UserQuestion]) {
        entries = questions.enumerated().map { Entry(key: Key(requestID: "", index: $0), question: $1) }
        id = ""
    }

    // MARK: Questions and their requests

    public var questions: [UserQuestion] { entries.map(\.question) }

    /// The requests asked here, in order.
    public var requestIDs: [String] {
        entries.reduce(into: []) { if $0.last != $1.key.requestID { $0.append($1.key.requestID) } }
    }

    public func key(question: Int) -> Key? { entries.indices.contains(question) ? entries[question].key : nil }
    /// Where a question is now; nil once its request went.
    public func index(of key: Key) -> Int? { entries.firstIndex { $0.key == key } }

    /// Whether both ask the same questions of the same requests, whatever the answers.
    public func asksSame(as other: QuestionDraft) -> Bool {
        entries.elementsEqual(other.entries) { $0.key == $1.key && $0.question == $1.question }
    }

    /// Whether `request`'s questions, as it asks them now, are in this draft.
    func asks(_ request: PermissionRequest) -> Bool {
        entries.filter { $0.key.requestID == request.id }.map(\.question) == (request.questions ?? [])
    }

    /// The draft over the requests pending now (#1703): a request's answers stay while it waits with the same questions, a
    /// new one's questions join, a gone one's leave. The shown question stays; if it left, the first open one shows.
    /// None of this draft's requests left: a fresh card.
    public func reconciled(with requests: [PermissionRequest]) -> QuestionDraft {
        var next = QuestionDraft(requests: requests)
        let asked = Dictionary(grouping: entries) { $0.key.requestID }
        var kept: [Key: Entry] = [:]
        for (requestID, fresh) in Dictionary(grouping: next.entries, by: { $0.key.requestID }) {
            guard let old = asked[requestID], old.map(\.question) == fresh.map(\.question) else { continue }
            for entry in old { kept[entry.key] = entry }
        }
        guard !kept.isEmpty else { return next }
        next = QuestionDraft(id: id, entries: next.entries.map { kept[$0.key] ?? $0 })
        if let shown = key(question: page), kept[shown] != nil, let index = next.index(of: shown) {
            next.page = index
        } else {
            next.page = next.entries.indices.first { !next.isSettled(question: $0) } ?? next.entries.count - 1
        }
        return next
    }

    private init(id: String, entries: [Entry]) {
        self.id = id
        self.entries = entries
    }

    // MARK: Paging

    public var isFirst: Bool { page == 0 }
    public var isLast: Bool { page >= entries.count - 1 }
    public mutating func next() { if !isLast { page += 1 } }
    public mutating func previous() { if !isFirst { page -= 1 } }
    /// A tab chosen directly (#939); out of range changes nothing.
    public mutating func show(page: Int) { if entries.indices.contains(page) { self.page = page } }

    // MARK: Skipping

    public func isSkipped(question: Int) -> Bool { entries.indices.contains(question) && entries[question].isSkipped }

    /// Skips the shown question only: its choice goes (the note and Other's text stay; answering it again unskips it) and
    /// the next question shows, from the last one the first still open. True when none is left: the card submits.
    public mutating func skip() -> Bool {
        guard entries.indices.contains(page) else { return false }
        entries[page].selection = []
        entries[page].isOtherChosen = false
        entries[page].isSkipped = true
        if !isLast {
            next()
            return false
        }
        guard let open = entries.indices.first(where: { !isSettled(question: $0) }) else { return true }
        page = open
        return false
    }

    // MARK: Other and notes (#939)

    /// Other is chosen: its row is a text field. On a single-select question it stands for the answer; on multi-select it
    /// is one more box (its text counts only while ticked).
    public func isOtherChosen(question: Int) -> Bool { entries.indices.contains(question) && entries[question].isOtherChosen }

    /// Picks Other (a click or its digit): a single choice drops the chosen option; multi-select toggles it.
    public mutating func pickOther(question: Int) {
        guard entries.indices.contains(question) else { return }
        entries[question].isSkipped = false
        if entries[question].question.multiSelect {
            entries[question].isOtherChosen.toggle()
        } else {
            entries[question].isOtherChosen = true
            entries[question].selection = []
        }
    }

    /// The note's section shows: opened by "Add note", or holding text (a draft from another window).
    public func showsNotes(question: Int) -> Bool {
        entries.indices.contains(question) && (entries[question].areNotesOpen || !entries[question].notes.isEmpty)
    }
    public mutating func openNotes(question: Int) {
        if entries.indices.contains(question) { entries[question].areNotesOpen = true }
    }

    /// The note's ×: closed, its text gone.
    public mutating func removeNotes(question: Int) {
        guard entries.indices.contains(question) else { return }
        entries[question].areNotesOpen = false
        entries[question].notes = ""
    }

    // MARK: Answers

    public func isSelected(option: Int, question: Int) -> Bool {
        entries.indices.contains(question) && entries[question].selection.contains(option)
    }

    public func otherText(question: Int) -> String { entries.indices.contains(question) ? entries[question].other : "" }

    public func notesText(question: Int) -> String { entries.indices.contains(question) ? entries[question].notes : "" }

    public func isAnswered(question: Int) -> Bool {
        guard entries.indices.contains(question) else { return false }
        let entry = entries[question]
        return !entry.selection.isEmpty || (entry.isOtherChosen && !trimmed(entry.other).isEmpty)
    }

    /// Answered or skipped: nothing more is needed from the person.
    public func isSettled(question: Int) -> Bool { isSkipped(question: question) || isAnswered(question: question) }

    public var currentSettled: Bool { isSettled(question: page) }

    public var isComplete: Bool { !entries.isEmpty && entries.indices.allSatisfy(isSettled(question:)) }

    /// Picks or unpicks an option. A single-select question keeps one option, and choosing it drops the "Other" text.
    public mutating func toggle(option: Int, question: Int) {
        guard entries.indices.contains(question), entries[question].question.options.indices.contains(option) else { return }
        entries[question].isSkipped = false
        var chosen = entries[question].selection
        if entries[question].question.multiSelect {
            if !chosen.insert(option).inserted { chosen.remove(option) }
        } else {
            let wasChosen = chosen.contains(option)
            chosen = wasChosen ? [] : [option]
            if !wasChosen {
                entries[question].other = ""
                entries[question].isOtherChosen = false
            }
        }
        entries[question].selection = chosen
    }

    /// A digit key: picks the option on a single-select question (choosing it again keeps it), toggles it on multi-select.
    public mutating func pick(option: Int, question: Int) {
        guard entries.indices.contains(question), entries[question].question.options.indices.contains(option) else { return }
        if entries[question].question.multiSelect || !isSelected(option: option, question: question) { toggle(option: option, question: question) }
    }

    /// Sets the "Other" text. On a single-select question a non-blank text replaces the chosen option.
    public mutating func setOther(_ text: String, question: Int) {
        guard entries.indices.contains(question) else { return }
        let changed = entries[question].other != text
        entries[question].other = text
        // Typing in Other chooses it (the field is its row); its unchanged text written back (the field going away after
        // the mark unticked it) is no typing.
        if changed, !text.isEmpty {
            entries[question].isOtherChosen = true
            entries[question].isSkipped = false
        }
        if !entries[question].question.multiSelect, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            entries[question].selection = []
        }
    }

    /// Sets a question's notes (sent beside the answer; never an answer by themselves).
    public mutating func setNotes(_ text: String, question: Int) {
        guard entries.indices.contains(question) else { return }
        entries[question].notes = text
    }

    /// Each request's reply, in order, once every question is settled (nil before): one answer per question, in question
    /// order: chosen labels in option order, then the typed answer; trimmed notes; the chosen option's preview on a
    /// single-select question. A skipped one answers `skipMessage`; a request with all of its own skipped is denied.
    public func decisions() -> [(requestID: String, decision: PermissionDecision)]? {
        guard isComplete else { return nil }
        return requestIDs.map { requestID in
            let own = entries.indices.filter { entries[$0].key.requestID == requestID }
            if own.allSatisfy(isSkipped(question:)) { return (requestID, Self.skipDecision) }
            return (requestID, .answers(own.map(answer(question:))))
        }
    }

    private func answer(question index: Int) -> QuestionAnswer {
        let entry = entries[index]
        let options = entry.question.options
        var parts = entry.selection.sorted().compactMap { options.indices.contains($0) ? options[$0].label : nil }
        let extra = entry.isOtherChosen ? trimmed(entry.other) : ""
        if !extra.isEmpty { parts.append(extra) }
        if entry.isSkipped { parts = [Self.skipMessage] }
        let note = trimmed(entry.notes)
        return QuestionAnswer(
            question: entry.question.question, answer: parts.joined(separator: ", "), notes: note.isEmpty ? nil : note,
            preview: preview(question: index, highlighted: nil)
        )
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: Previews

    /// Whether the card gives this question a preview pane: some option has a preview.
    public func hasPreviews(question: Int) -> Bool {
        entries.indices.contains(question) && entries[question].question.options.contains { $0.preview != nil }
    }

    /// What the preview pane shows: the highlighted (hovered) option's preview, else the chosen one's.
    public func preview(question: Int, highlighted: Int?) -> String? {
        shownPreviewOption(question: question, highlighted: highlighted).flatMap { entries[question].question.options[$0].preview }
    }

    /// The option whose preview the pane shows: the highlighted one when it has a preview, else a single-select
    /// question's chosen one (none for multi-select, a typed answer or nothing chosen).
    public func shownPreviewOption(question: Int, highlighted: Int?) -> Int? {
        guard entries.indices.contains(question) else { return nil }
        let options = entries[question].question.options
        if let highlighted, options.indices.contains(highlighted), options[highlighted].preview != nil { return highlighted }
        guard !entries[question].question.multiSelect, let chosen = entries[question].selection.first,
              options.indices.contains(chosen), options[chosen].preview != nil else { return nil }
        return chosen
    }
}
