import PercolatorClient
import PercolatorProtocol
import SwiftUI

extension AgentSession {
    /// The question card's draft, read from and written to the session (#594): a rebuilt card (a session switch, a tab
    /// move, another window) finds the answers where the person left them. With nothing pending any more (its row about
    /// to go) the card keeps asking `requests`, its row's, instead of collapsing.
    func questionDraftBinding(for requests: [PermissionRequest]) -> Binding<QuestionDraft> {
        Binding(get: {
            let draft = self.questionDraft
            return draft.questions.isEmpty ? QuestionDraft(requests: requests) : draft
        }, set: { self.setQuestionDraft($0) })
    }
}
