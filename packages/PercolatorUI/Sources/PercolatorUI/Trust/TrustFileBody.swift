import Foundation
import PercolatorClient
import PercolatorProtocol

/// What a trust review shows when a Claude project file is opened (#744): the change since the approved version when both
/// are known, else the file's contents, else why neither is shown. Repo-controlled text: every line goes through
/// `TrustDisplay.visible` (tabs kept). Pure.
public struct TrustFileBody: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        /// Against the approved version (an approval without the file diffs against nothing: all added).
        case diff([DiffLine])
        /// The current file, no approved version to compare with.
        case contents([String])
        /// Neither side can be shown.
        case unshown(String)
    }

    /// Longest body shown; the rest is cut with `truncatedNote`.
    public static let maxLines = 2_000

    public let content: Content
    /// Said under the body: why there's no diff, or that lines were cut.
    public let notes: [String]

    public var isDiff: Bool { if case .diff = content { true } else { false } }

    public init(_ file: TrustFile) {
        var notes: [String] = []
        // The approved text to compare with: "" when the approval had no such file, nil when it isn't known or shown.
        let old: String? = switch file.approved {
        case nil: nil
        case let version?: version.exists ? version.text : ""
        }
        if file.approved == nil {
            notes.append(String(localized: "Percolator has no copy of an approved version, so only the current file is shown.", bundle: #bundle))
        } else if let reason = file.approved?.unshownReason {
            notes.append(String(localized: "The approved version isn't shown. \(reason)", bundle: #bundle))
        }
        var content: Content
        if file.current.exists, let text = file.current.text {
            let new = Self.lines(text)
            if let old, Self.lines(old).count <= Self.maxLines, new.count <= Self.maxLines {
                content = .diff(EditDiff.lines(old: Self.lines(old).joined(separator: "\n"), new: new.joined(separator: "\n")))
            } else {
                // Past the cap a line diff costs too much for what it shows: the first lines, without the diff.
                if old != nil { notes.append(String(localized: "It's too long to compare with the approved version.", bundle: #bundle)) }
                content = .contents(new)
            }
        } else if file.current.exists {
            content = .unshown(file.current.unshownReason ?? String(localized: "It can't be shown.", bundle: #bundle))
        } else if let old, !old.isEmpty {
            content = .diff(EditDiff.lines(old: Self.lines(old).prefix(Self.maxLines + 1).joined(separator: "\n"), new: ""))
            notes.append(String(localized: "The file was deleted since you approved it.", bundle: #bundle))
        } else {
            content = .unshown(String(localized: "The file isn't there any more.", bundle: #bundle))
        }
        let total: Int
        (content, total) = Self.capped(content)
        if total > Self.maxLines {
            notes.append(String(localized: "Showing the first \(Self.maxLines) of \(total) lines.", bundle: #bundle))
        }
        self.content = content
        self.notes = notes
    }

    /// `content` with its lines made visible and cut to `maxLines`, and its line count before the cut.
    private static func capped(_ content: Content) -> (Content, Int) {
        switch content {
        case .diff(let lines):
            let shown = lines.prefix(maxLines).map { DiffLine(kind: $0.kind, text: visible($0.text)) }
            return (.diff(shown), lines.count)
        case .contents(let lines):
            return (.contents(lines.prefix(maxLines).map(visible)), lines.count)
        case .unshown:
            return (content, 0)
        }
    }

    /// `text`'s lines, a CRLF line's `\r` dropped (a lone `\r` inside a line stays, made visible).
    private static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    }

    private static func visible(_ line: String) -> String {
        line.split(separator: "\t", omittingEmptySubsequences: false).map { TrustDisplay.visible(String($0)) }.joined(separator: "\t")
    }
}
