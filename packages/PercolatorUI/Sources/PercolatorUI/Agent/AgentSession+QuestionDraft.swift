import PercolatorClient
import PercolatorProtocol
import SwiftUI

extension AgentSession {
    /// The question card's draft for a pending request, read from and written to the session (#594): a rebuilt card (a
    /// session switch, a tab move, another window) finds the answers where the person left them.
    func questionDraftBinding(for request: PermissionRequest) -> Binding<QuestionDraft> {
        Binding(get: { self.questionDraft(for: request) }, set: { self.setQuestionDraft($0, for: request.id) })
    }
}
