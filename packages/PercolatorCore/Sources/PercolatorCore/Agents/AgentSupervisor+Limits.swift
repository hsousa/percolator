import Foundation
import PercolatorProtocol

extension AgentSupervisor {
    /// What `new` leaves stored over `stored`. One that has already reset clears only a limit of its own kind: an active
    /// stored limit of another kind stays. One without a reset (a 429 result after the rate limit event that said when)
    /// keeps an active stored limit's reset and kind unless it names another kind.
    static func merged(_ new: AgentLimit, over stored: AgentLimit?, at date: Date, accountID: AccountID?) -> AgentLimit? {
        var limit = new
        limit.accountID = accountID
        if new.resetsAt != nil {
            if new.isActive(at: date) { return limit }
            guard let stored, stored.isActive(at: date), stored.kind != new.kind else { return nil }
            return stored
        }
        guard let stored, stored.isActive(at: date), new.kind == .other || new.kind == stored.kind else { return limit }
        limit.kind = stored.kind
        limit.resetsAt = stored.resetsAt
        limit.overageAvailable = new.overageAvailable ?? stored.overageAvailable
        return limit
    }
}
