import Foundation

/// A transcript row's top and bottom inset (#660), shared by the layouts and the iOS stack: tool and thinking
/// one-liners sit closer together than messages, so a run of tool calls reads as one quiet group.
enum TranscriptRowInsets {
    /// Messages, notices, the turn footer and cards (an answered question).
    static let standard = Double(Spacing.l) / 2
    /// Above an agent reply: more than `standard` so prose breathes under a tool line (its bottom has the action strip).
    static let replyTop = Double(Spacing.l)
    /// Tool lines (a subagent's included) and thoughts.
    static let compact = 3.0

    static func vertical(for item: TranscriptItem) -> Double {
        guard case .row(let row) = item else { return standard }
        switch row {
        case .tool(let tool): return AnsweredQuestions.entries(for: tool) == nil ? compact : standard
        case .toolGroup: return compact
        case .thinking: return compact
        default: return standard
        }
    }
}
