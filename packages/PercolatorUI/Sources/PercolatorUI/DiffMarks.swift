import PercolatorProtocol
import SwiftUI

/// The diff vocabulary, ONE home (#1448): a line's `+`/`−` mark and wash, and the `+N`/`−M` count text. The transcript's
/// diffs (`DiffLayout`, `InlineDiffView`) and the diff tab (`DiffFileView`, bars, cards, navigator) can't share a view
/// (ADR 0014), so they read these.
public enum DiffMarks {
    /// A line's side of the change.
    public enum Side: Equatable, Sendable {
        case added, removed, unchanged
    }

    /// Behind an added or removed line, over `Color.diffAdded`/`.diffRemoved`.
    public static let washOpacity = 0.18

    /// A line's mark: `+`, `−` (U+2212, never a hyphen) or a space, so a change never rests on colour alone.
    public static func mark(_ side: Side) -> String {
        switch side {
        case .added: "+"
        case .removed: "\u{2212}"
        case .unchanged: " "
        }
    }

    /// A line's background: its diff colour at `washOpacity`, clear when unchanged.
    public static func wash(_ side: Side) -> Color {
        switch side {
        case .added: .diffAdded.opacity(washOpacity)
        case .removed: .diffRemoved.opacity(washOpacity)
        case .unchanged: .clear
        }
    }

    /// A line count behind its mark ("+3", "−2"); past `cap`, "−999+" (a huge diff never widens its row).
    public static func count(_ count: Int, _ side: Side, cap: Int? = nil) -> String {
        let number = cap.map { count > $0 ? "\($0)+" : "\(count)" } ?? "\(count)"
        return mark(side) + number
    }
}

extension DiffMarks.Side {
    /// The diff tab's line.
    public init(_ kind: DiffHunkLine.Kind) {
        switch kind {
        case .added: self = .added
        case .removed: self = .removed
        case .context: self = .unchanged
        }
    }

    /// The transcript's line; a hunk range or note has no side.
    public init(_ kind: DiffLine.Kind) {
        switch kind {
        case .added: self = .added
        case .removed: self = .removed
        case .context, .hunk, .note: self = .unchanged
        }
    }
}
