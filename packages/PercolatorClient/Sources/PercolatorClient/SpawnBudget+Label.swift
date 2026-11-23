import Foundation
import PercolatorProtocol

extension SpawnBudget {
    /// The parent row menu's line (#704): "Spawn budget: 2 of 5 left · 2 concurrent". `spent` past `max` reads 0 left.
    public var menuLabel: String {
        let left = Swift.max(0, max - spent)
        return String(localized: "Spawn budget: \(left) of \(max) left · \(maxConcurrent) concurrent")
    }
}
