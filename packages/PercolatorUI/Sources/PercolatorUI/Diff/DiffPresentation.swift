import Foundation
import PercolatorProtocol

/// What the diff surface shows, derived from the wire models. Pure, so the glyphs, counts and emphasis are tested.
public enum DiffPresentation {
    public struct Row: Equatable, Identifiable, Sendable {
        public enum Kind: Equatable, Sendable {
            case hunkHeader(String)
            /// A line plus, for a changed line paired with its counterpart, the UTF-16 range that differs.
            case line(DiffHunkLine, emphasis: Range<Int>?)
        }

        public let id: String
        public let kind: Kind
    }

    public static func label(for status: DiffFileStatus) -> LocalizedStringResource {
        switch status {
        case .added: LocalizedStringResource("Added", bundle: #bundle)
        case .modified: LocalizedStringResource("Modified", bundle: #bundle)
        case .deleted: LocalizedStringResource("Deleted", bundle: #bundle)
        case .renamed: LocalizedStringResource("Renamed", bundle: #bundle)
        case .untracked: LocalizedStringResource("Untracked", bundle: #bundle)
        }
    }

    /// `+12 −3`, or `binary` for a binary file.
    public static func counts(_ file: DiffFileSummary) -> String {
        file.isBinary ? String(localized: "binary", bundle: #bundle)
            : DiffMarks.count(file.additions, .added) + " " + DiffMarks.count(file.deletions, .removed)
    }

    /// The highlighter's language name for the file's extension (nil: shown plain).
    public static func language(forPath path: String) -> String? {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext.isEmpty ? nil : ext
    }

    /// The part of each line that differs, as the middle between their common prefix and suffix (UTF-16 offsets). nil when a
    /// line has nothing different (identical lines have no emphasis).
    public static func emphasis(old: String, new: String) -> (old: Range<Int>?, new: Range<Int>?) {
        let before = Array(old.utf16)
        let after = Array(new.utf16)
        var prefix = 0
        while prefix < before.count, prefix < after.count, before[prefix] == after[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < before.count - prefix, suffix < after.count - prefix,
              before[before.count - 1 - suffix] == after[after.count - 1 - suffix] { suffix += 1 }
        let oldRange = prefix ..< (before.count - suffix)
        let newRange = prefix ..< (after.count - suffix)
        return (oldRange.isEmpty ? nil : oldRange, newRange.isEmpty ? nil : newRange)
    }

    /// How many monospaced columns a line takes: a tab up to the next 4-column stop (wider than the text system's 28pt
    /// default stops at code sizes), a wide (East Asian or emoji) character two. An upper bound, so the line fits.
    public static func columns(_ text: String) -> Int {
        var columns = 0
        for character in text {
            if character == "\t" {
                columns += 4 - columns % 4
            } else if let scalar = character.unicodeScalars.first, isWide(scalar) || character.unicodeScalars.count > 1 && scalar.properties.isEmoji {
                columns += 2
            } else {
                columns += 1
            }
        }
        return columns
    }

    /// About how many rows `file` has before its hunks are here (#1653): its changed lines and, unless one side is
    /// missing, a hunk's header and context. More hunks have more; nil when it shows no lines.
    static func estimatedRows(_ file: DiffFileSummary) -> Int? {
        let changed = file.additions + file.deletions
        guard changed > 0, !file.isBinary else { return nil }
        return switch file.status {
        case .added, .untracked, .deleted: changed + 1
        case .modified, .renamed: changed + 7
        }
    }

    private static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isEmojiPresentation { return true }
        return switch scalar.value {
        case 0x1100 ... 0x115F, 0x2E80 ... 0x303E, 0x3041 ... 0x33FF, 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xA000 ... 0xA4CF,
             0xAC00 ... 0xD7A3, 0xF900 ... 0xFAFF, 0xFE30 ... 0xFE4F, 0xFF00 ... 0xFF60, 0xFFE0 ... 0xFFE6, 0x20000 ... 0x3FFFD: true
        default: false
        }
    }

    /// The file as flat rows: each hunk's header, then its lines, with a removed line and the added line that follows it
    /// (one-to-one runs) carrying word-level emphasis.
    public static func rows(for file: DiffFile) -> [Row] {
        var rows: [Row] = []
        for (hunkIndex, hunk) in file.hunks.enumerated() {
            rows.append(Row(id: "h\(hunkIndex)", kind: .hunkHeader(hunk.header)))
            let lines = hunk.lines
            var index = 0
            while index < lines.count {
                var removed: [Int] = []
                while index < lines.count, lines[index].kind == .removed { removed.append(index); index += 1 }
                var added: [Int] = []
                while index < lines.count, lines[index].kind == .added { added.append(index); index += 1 }
                if !removed.isEmpty || !added.isEmpty {
                    let paired = removed.count == added.count
                    for (offset, position) in removed.enumerated() {
                        let range = paired ? emphasis(old: lines[position].text, new: lines[added[offset]].text).old : nil
                        rows.append(Row(id: "h\(hunkIndex)l\(position)", kind: .line(lines[position], emphasis: range)))
                    }
                    for (offset, position) in added.enumerated() {
                        let range = paired ? emphasis(old: lines[removed[offset]].text, new: lines[position].text).new : nil
                        rows.append(Row(id: "h\(hunkIndex)l\(position)", kind: .line(lines[position], emphasis: range)))
                    }
                    continue
                }
                rows.append(Row(id: "h\(hunkIndex)l\(index)", kind: .line(lines[index], emphasis: nil)))
                index += 1
            }
        }
        return rows
    }
}
