import PercolatorProtocol
import SwiftUI

enum QuestionAnswers {
    static func isComplete(questions: [UserQuestion], selections: [Int: Set<Int>]) -> Bool {
        questions.indices.allSatisfy { !(selections[$0] ?? []).isEmpty }
    }

    static func decision(questions: [UserQuestion], selections: [Int: Set<Int>]) -> PermissionDecision? {
        guard isComplete(questions: questions, selections: selections) else { return nil }
        var answers: [String: String] = [:]
        for (index, question) in questions.enumerated() {
            let chosen = (selections[index] ?? []).sorted().compactMap { question.options.indices.contains($0) ? question.options[$0].label : nil }
            answers[question.question] = chosen.joined(separator: ", ")
        }
        return .answer(answers)
    }
}

/// `AskUserQuestion`: options as radio buttons (single) or checkboxes (multi), one Submit.
struct QuestionBlock: View {
    let request: PermissionRequest
    let isResponding: Bool
    let respond: (PermissionDecision) -> Void
    @State private var selections: [Int: Set<Int>] = [:]

    private var questions: [UserQuestion] { request.questions ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(alignment: .top, spacing: Spacing.l) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).font(.title3)
                    .accessibilityLabel(Text("Waiting on you", bundle: .module))
                VStack(alignment: .leading, spacing: Spacing.l) {
                    ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                        VStack(alignment: .leading, spacing: Spacing.s) {
                            if let header = question.header { Text(verbatim: header).font(.caption).foregroundStyle(.secondary) }
                            Text(verbatim: question.question).font(.headline)
                            ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                                Toggle(isOn: binding(index, optionIndex, multi: question.multiSelect)) {
                                    VStack(alignment: .leading) {
                                        Text(verbatim: option.label)
                                        if let detail = option.description { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                                .toggleStyle(.checkbox) // single-select is enforced by `binding`
                                .accessibilityIdentifier("question-option-\(index)-\(optionIndex)")
                            }
                        }
                    }
                    Button {
                        if let decision = QuestionAnswers.decision(questions: questions, selections: selections) { respond(decision) }
                    } label: { Text("Submit", bundle: .module) }
                    .buttonStyle(.borderedProminent)
                    .disabled(isResponding || !QuestionAnswers.isComplete(questions: questions, selections: selections))
                    .accessibilityIdentifier("question-submit")
                }
            }
            .padding(.vertical, Spacing.l)
            Divider()
        }
        .accessibilityElement(children: .contain)
    }

    private func binding(_ question: Int, _ option: Int, multi: Bool) -> Binding<Bool> {
        Binding(
            get: { selections[question]?.contains(option) ?? false },
            set: { on in
                var chosen = multi ? (selections[question] ?? []) : []
                if on { chosen.insert(option) } else { chosen.remove(option) }
                selections[question] = chosen
            }
        )
    }
}
