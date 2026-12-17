import PercolatorClient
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

// MARK: File status

extension DiffMarks {
    /// A status mark's colour: the diff colours, or the text's secondary colour (renamed).
    public enum StatusTone: Equatable, Sendable {
        case added, modified, removed, secondary

        /// nil: `.secondary`.
        public var color: Color? {
            switch self {
            case .added: .diffAdded
            case .modified: .diffModified
            case .removed: .diffRemoved
            case .secondary: nil
            }
        }
    }

    /// A file's change status as ONE mark (#1452) in Files, the diff tab and its navigator: a coloured letter, so the
    /// status never rests on colour alone; `label` says it in words.
    public struct StatusMark: Equatable, Sendable {
        public let letter: String
        public let tone: StatusTone
        public let label: String
    }

    public static func status(_ status: DiffFileStatus) -> StatusMark {
        let label = String(localized: DiffPresentation.label(for: status))
        return switch status {
        case .added: StatusMark(letter: "A", tone: .added, label: label)
        case .modified: StatusMark(letter: "M", tone: .modified, label: label)
        case .deleted: StatusMark(letter: "D", tone: .removed, label: label)
        case .renamed: StatusMark(letter: "R", tone: .secondary, label: label)
        case .untracked: StatusMark(letter: "U", tone: .added, label: label)
        }
    }

    /// The Files tree's mark: the diff tab's letter and tone, its own (lower-case) words.
    public static func status(_ mark: FileTreeModel.Mark) -> StatusMark {
        let shared = status(DiffFileStatus(mark))
        return StatusMark(letter: shared.letter, tone: shared.tone, label: FilePresentation.markLabel(mark))
    }
}

/// Draws a `DiffMarks.StatusMark`: the letter in its colour; on a selected row in a focused list (increased background
/// prominence) it follows the text colour. Decorative unless `announces`: the row's value says the status.
public struct FileStatusMark: View {
    let mark: DiffMarks.StatusMark
    var announces = false
    @Environment(\.backgroundProminence) private var prominence

    public init(_ mark: DiffMarks.StatusMark, announces: Bool = false) {
        self.mark = mark
        self.announces = announces
    }

    static func followsText(prominence: BackgroundProminence) -> Bool { prominence == .increased }

    private var style: AnyShapeStyle {
        if Self.followsText(prominence: prominence) { return AnyShapeStyle(.primary) }
        return mark.tone.color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary)
    }

    public var body: some View {
        Text(verbatim: mark.letter)
            .font(.caption.monospaced().weight(.semibold))
            .foregroundStyle(style)
            // Never squeezed to "…" by a tight header (lowest layout priority there).
            .fixedSize()
            .help(mark.label)
            .accessibilityLabel(Text(verbatim: mark.label))
            .accessibilityHidden(!announces)
    }
}

extension DiffFileStatus {
    init(_ mark: FileTreeModel.Mark) {
        switch mark {
        case .added: self = .added
        case .modified: self = .modified
        case .deleted: self = .deleted
        case .renamed: self = .renamed
        case .untracked: self = .untracked
        }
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
