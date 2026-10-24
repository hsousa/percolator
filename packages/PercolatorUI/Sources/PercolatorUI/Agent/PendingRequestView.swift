import PercolatorProtocol
import SwiftUI

/// A request the agent is waiting on: questions get `QuestionBlock`, everything else `ApprovalBlock`.
struct PendingRequestView: View {
    let request: PermissionRequest
    /// A respond for this request is in flight: its buttons are disabled.
    let isResponding: Bool
    /// Whether this block's buttons take ⏎ / ⌘⌫.
    let bindsShortcuts: Bool
    let respond: (PermissionDecision) -> Void

    var body: some View {
        if request.questions?.isEmpty == false {
            QuestionBlock(request: request, isResponding: isResponding, bindsShortcuts: bindsShortcuts, respond: respond)
        } else {
            ApprovalBlock(request: request, isResponding: isResponding, bindsShortcuts: bindsShortcuts, respond: respond)
        }
    }
}
