import Foundation
@testable import PercolatorProtocol

/// Version 245's prompt-first field pins (#1616): 228's plus the work item.
extension WireSurfaceTests {
    static let promptFirstFields245: [String: [String]] = promptFirstFields228.merging([
        "Session": ((promptFirstFields228["Session"] ?? []) + ["workItem"]).sorted(),
        "SessionCreateParams": ((promptFirstFields228["SessionCreateParams"] ?? []) + ["workItem"]).sorted(),
        "WorkItem": ["key", "reference", "repository", "tracker", "url"],
    ]) { $1 }
}
