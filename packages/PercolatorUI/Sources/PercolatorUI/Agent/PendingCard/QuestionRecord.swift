import Foundation
import PercolatorClient
import PercolatorProtocol

/// What an `AskUserQuestion` call records once nothing waits on it (#939): the pending card morphs into it in place.
/// Answered = the result's `questionAnswers`; skipped = the error result Skip's denial leaves
/// (`QuestionDraft.skipDecision`); anything else (interrupted, denied, no result: the agent exited) = not answered. The
/// entries carry the call's questions and options so the record expands to the full card, read-only.
struct QuestionRecord: Equatable {
    enum Outcome: Equatable { case answered, skipped, notAnswered }

    struct Entry: Equatable {
        let header: String?
        let question: String
        let options: [QuestionOption]
        let multiSelect: Bool
        /// What was answered, as sent; nil when skipped or not answered.
        let answer: String?
        /// The options the answer names.
        let chosen: Set<Int>
        /// What the answer holds beyond the options (the typed Other); nil when nothing.
        let other: String?
        let notes: String?
        let preview: String?
        /// Skipped beside answered questions (its answer is `QuestionDraft.skipMessage`).
        var isSkipped = false

        /// What the compact record shows after ↳: the chosen labels in option order without "(Recommended)", then the
        /// typed text; "Skipped" for one skipped beside answered ones; nil when nothing was answered.
        var shownAnswer: String? {
            if isSkipped { return String(localized: "Skipped", bundle: .module) }
            guard answer != nil else { return nil }
            var parts = chosen.sorted().map { QuestionDraft.displayLabel(options[$0].label) }
            if let other { parts.append(other) }
            return parts.isEmpty ? answer : parts.joined(separator: ", ")
        }
    }

    let outcome: Outcome
    let entries: [Entry]

    /// The questions the title counts: those not skipped.
    var titleCount: Int { entries.count { !$0.isSkipped } }

    /// The text a skipped question's result carries (Claude may wrap it).
    static var skipMessage: String { QuestionDraft.skipMessage }

    /// Nil for any other tool, and for a success without answers (a daemon before #407: it stays a tool line).
    static func make(for tool: ToolRow) -> QuestionRecord? {
        guard tool.name == AnsweredQuestions.toolName else { return nil }
        let questions = Self.questions(in: tool.input)
        if let answers = tool.result?.questionAnswers, !answers.isEmpty, tool.result?.isError != true {
            var byText: [String: UserQuestion] = [:]
            for question in questions where byText[question.question] == nil { byText[question.question] = question }
            return QuestionRecord(outcome: .answered, entries: answers.map { answered($0, question: byText[$0.question]) })
        }
        guard tool.denial != nil || tool.result == nil || tool.result?.isError == true else { return nil }
        let skipped = tool.denial == nil && tool.result?.content.contains(skipMessage) == true
        return QuestionRecord(outcome: skipped ? .skipped : .notAnswered, entries: questions.map(unanswered))
    }

    /// "Answered", "Answered · 2 questions", "Skipped", "Not answered · turn stopped".
    static func title(_ outcome: Outcome, count: Int) -> String {
        switch outcome {
        case .answered where count > 1: String(localized: "Answered · \(count) questions", bundle: .module)
        case .answered: String(localized: "Answered", bundle: .module)
        case .skipped: String(localized: "Skipped", bundle: .module)
        case .notAnswered: String(localized: "Not answered · turn stopped", bundle: .module)
        }
    }

    static func toggleTitle(expanded: Bool, count: Int) -> String {
        switch (expanded, count > 1) {
        case (false, false): String(localized: "Show question", bundle: .module)
        case (false, true): String(localized: "Show questions", bundle: .module)
        case (true, false): String(localized: "Hide question", bundle: .module)
        case (true, true): String(localized: "Hide questions", bundle: .module)
        }
    }

    // MARK: Entries

    private static func answered(_ answer: QuestionAnswer, question: UserQuestion?) -> Entry {
        let options = question?.options ?? []
        let multi = question?.multiSelect ?? false
        if answer.answer == skipMessage {
            return Entry(header: question?.header, question: answer.question, options: options, multiSelect: multi,
                         answer: nil, chosen: [], other: nil, notes: answer.notes, preview: nil, isSkipped: true)
        }
        var chosen: Set<Int> = []
        var rest: [String] = []
        // A single answer is one label or the typed text, whatever it contains; multi-select joins with ", ".
        let parts = multi ? answer.answer.components(separatedBy: ", ") : [answer.answer]
        for part in parts {
            if let index = options.firstIndex(where: { $0.label == part }) { chosen.insert(index) } else if !part.isEmpty { rest.append(part) }
        }
        return Entry(header: question?.header, question: answer.question, options: options, multiSelect: multi,
                     answer: answer.answer, chosen: chosen, other: rest.isEmpty ? nil : rest.joined(separator: ", "),
                     notes: answer.notes, preview: answer.preview)
    }

    private static func unanswered(_ question: UserQuestion) -> Entry {
        Entry(header: question.header, question: question.question, options: question.options, multiSelect: question.multiSelect,
              answer: nil, chosen: [], other: nil, notes: nil, preview: nil)
    }

    /// The call's `questions` input; malformed entries are skipped.
    static func questions(in input: JSONValue) -> [UserQuestion] {
        (input["questions"]?.arrayValue ?? []).compactMap { value in
            guard let text = value["question"]?.stringValue else { return nil }
            let options = (value["options"]?.arrayValue ?? []).compactMap { option -> QuestionOption? in
                guard let label = option["label"]?.stringValue else { return nil }
                return QuestionOption(label: label, description: option["description"]?.stringValue, preview: option["preview"]?.stringValue)
            }
            return UserQuestion(question: text, header: value["header"]?.stringValue, options: options,
                                multiSelect: value["multiSelect"]?.boolValue ?? false)
        }
    }
}
