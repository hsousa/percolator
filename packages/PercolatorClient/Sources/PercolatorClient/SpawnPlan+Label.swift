import Foundation
import PercolatorProtocol

extension SpawnPlan {
    /// The parent row menu's line (#1069): "Plan: 2 of 5 sessions left", or "Plan waiting for you (3 sessions)".
    public var menuLabel: String {
        if isPending { return String(localized: "Plan waiting for you (\(items.count) sessions)") }
        return String(localized: "Plan: \(unspentItems.count) of \(items.count) sessions left")
    }
}
