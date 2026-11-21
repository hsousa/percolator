import Foundation

/// A transcript row's top and bottom inset (#660), shared by the layouts and the iOS stack: tool and thinking
/// one-liners sit closer together than messages, so a run of tool calls reads as one quiet group.
enum TranscriptRowInsets {
    /// Messages, notices, the turn footer and cards (an answered question).
    static let standard = Double(Spacing.l) / 2
    /// Above an agent reply: close to the space under it (`standard` + the macOS action strip, 30), so prose sits
    /// evenly between what precedes and follows it.
    static let replyTop = Double(Spacing.xxl)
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
