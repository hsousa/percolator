import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A request the agent is waiting on: questions get `QuestionBlock`, everything else `ApprovalBlock`.
struct PendingRequestView: View {
    let request: PermissionRequest
    /// A question request's answers so far (`AgentSession.questionDraftBinding(for:)`); unused by approvals.
    let draft: Binding<QuestionDraft>
    /// A respond for this request is in flight: its buttons are disabled.
    let isResponding: Bool
    /// Whether this block's buttons take ⏎ / ⌘⌫.
    let bindsShortcuts: Bool
    /// `PendingRequestLayout.bodyMaxHeight` of the surface; nil = not measured yet (no cap).
    var bodyMaxHeight: Double?
    let respond: (PermissionDecision) -> Void

    var body: some View {
        if request.questions?.isEmpty == false {
            QuestionBlock(
                request: request, draft: draft, isResponding: isResponding, bindsShortcuts: bindsShortcuts,
                bodyMaxHeight: bodyMaxHeight, respond: respond
            )
        } else {
            ApprovalBlock(
                request: request, isResponding: isResponding, bindsShortcuts: bindsShortcuts, bodyMaxHeight: bodyMaxHeight,
                respond: respond
            )
        }
    }
}
