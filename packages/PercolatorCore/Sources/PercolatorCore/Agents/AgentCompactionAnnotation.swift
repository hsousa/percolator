import Foundation
import PercolatorProtocol

/// What an agent-requested compaction (#1333) adds to its boundary notice: "Conversation compacted · 27k → 8.1k tokens"
/// becomes "Conversation compacted by agent · 27k → 8.1k tokens · Next: <next>", the one row the compaction leaves.
struct AgentCompactionAnnotation: Sendable, Equatable {
    /// Longest `next` shown in the notice, ellipsis included (the agent still gets all of it).
    static let maxNextLength = 240

    var next: String?

    /// The boundary notice ("Conversation compacted …"), the only notice the annotation applies to.
    static func isCompactionNotice(_ text: String) -> Bool { text.hasPrefix("Conversation compacted") }

    func annotated(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "Conversation compacted", with: "Conversation compacted by agent", options: .anchored)
        if let next = next?.trimmingCharacters(in: .whitespacesAndNewlines), !next.isEmpty {
            let single = next.split(whereSeparator: \.isNewline).joined(separator: " ")
            let shown = single.count > Self.maxNextLength ? String(single.prefix(Self.maxNextLength - 1)) + "…" : single
            result += " · Next: \(shown)"
        }
        return result
    }
}
