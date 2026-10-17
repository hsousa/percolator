import Foundation
import PercolatorProtocol

/// Parses git's diff output into the wire's structured form. Pure: the text comes from `DiffComputer`.
enum DiffParser {
    struct ParsedFile: Equatable {
        var hunks: [DiffHunk]
        var isBinary: Bool
    }

    struct NumstatEntry: Equatable {
        var path: String
        var oldPath: String?
        var additions: Int
        var deletions: Int
        var isBinary: Bool
    }

    struct NameStatusEntry: Equatable {
        var status: DiffFileStatus
        var path: String
        var oldPath: String?
    }

    /// One file's `git diff` output: the hunks after the `---`/`+++` header, or `isBinary` for a binary file.
    static func parse(_ text: String) -> ParsedFile {
        var hunks: [DiffHunk] = []
        var isBinary = false
        var current: (header: String, range: (Int, Int, Int, Int))?
        var lines: [DiffHunkLine] = []
        var oldNumber = 0
        var newNumber = 0

        func flush() {
            guard let current else { return }
            hunks.append(DiffHunk(
                header: current.header, oldStart: current.range.0, oldCount: current.range.1,
                newStart: current.range.2, newCount: current.range.3, lines: lines
            ))
        }

        // Split on scalars: as Characters "\r\n" is one grapheme and would never match "\n"; a trailing "\r" stays in the text.
        for raw in text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("@@") {
                flush()
                lines = []
                guard let range = parseHeader(line) else {
                    current = nil
                    continue
                }
                current = (line, range)
                oldNumber = range.0
                newNumber = range.2
                continue
            }
            guard current != nil else {
                if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") { isBinary = true }
                continue
            }
            // Git never emits a fully empty line inside a hunk (an empty context line is a single space).
            guard let marker = line.unicodeScalars.first else { continue }
            let body = String(line.unicodeScalars.dropFirst())
            switch marker {
            case " ":
                lines.append(DiffHunkLine(kind: .context, oldNumber: oldNumber, newNumber: newNumber, text: body))
                oldNumber += 1
                newNumber += 1
            case "-":
                lines.append(DiffHunkLine(kind: .removed, oldNumber: oldNumber, newNumber: nil, text: body))
                oldNumber += 1
            case "+":
                lines.append(DiffHunkLine(kind: .added, oldNumber: nil, newNumber: newNumber, text: body))
                newNumber += 1
            default:
                break // "\ No newline at end of file"
            }
        }
        flush()
        return ParsedFile(hunks: hunks, isBinary: isBinary)
    }

    /// `@@ -a[,b] +c[,d] @@ section`: a missing count means one line.
    private static func parseHeader(_ line: String) -> (Int, Int, Int, Int)? {
        let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
        guard parts.count >= 4, parts[0] == "@@", parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
        func range(_ text: Substring) -> (Int, Int)? {
            let pieces = text.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard let first = pieces.first, let start = Int(first) else { return nil }
            guard pieces.count > 1 else { return (start, 1) }
            guard let count = Int(pieces[1]) else { return nil }
            return (start, count)
        }
        guard let old = range(parts[1]), let new = range(parts[2]) else { return nil }
        return (old.0, old.1, new.0, new.1)
    }

    /// `git diff --numstat -z -M`: `adds<TAB>dels<TAB>path<NUL>`, or for a rename `adds<TAB>dels<TAB><NUL>old<NUL>new<NUL>`.
    /// Binary files report `-` for both counts.
    static func parseNumstat(_ text: String) -> [NumstatEntry] {
        let fields = text.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var entries: [NumstatEntry] = []
        var index = 0
        while index < fields.count {
            let columns = fields[index].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard columns.count == 3 else {
                index += 1
                continue
            }
            let binary = columns[0] == "-"
            let additions = Int(columns[0]) ?? 0
            let deletions = Int(columns[1]) ?? 0
            if columns[2].isEmpty, index + 2 < fields.count {
                entries.append(NumstatEntry(path: fields[index + 2], oldPath: fields[index + 1], additions: additions, deletions: deletions, isBinary: binary))
                index += 3
            } else {
                entries.append(NumstatEntry(path: String(columns[2]), oldPath: nil, additions: additions, deletions: deletions, isBinary: binary))
                index += 1
            }
        }
        return entries
    }

    /// `git diff --name-status -z -M`: `X<NUL>path<NUL>`, or `Rnn<NUL>old<NUL>new<NUL>` for renames and copies.
    /// A rename keeps its old path; a copy (`C`) maps to `.added` (no old path); any other code (`T`, `U`, ...) to `.modified`.
    static func parseNameStatus(_ text: String) -> [NameStatusEntry] {
        let fields = text.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var entries: [NameStatusEntry] = []
        var index = 0
        while index < fields.count {
            let code = fields[index]
            switch code.first {
            case "R"? where index + 2 < fields.count:
                entries.append(NameStatusEntry(status: .renamed, path: fields[index + 2], oldPath: fields[index + 1]))
                index += 3
            case "C"? where index + 2 < fields.count:
                entries.append(NameStatusEntry(status: .added, path: fields[index + 2], oldPath: nil))
                index += 3
            case "A"? where index + 1 < fields.count:
                entries.append(NameStatusEntry(status: .added, path: fields[index + 1], oldPath: nil))
                index += 2
            case "D"? where index + 1 < fields.count:
                entries.append(NameStatusEntry(status: .deleted, path: fields[index + 1], oldPath: nil))
                index += 2
            case _? where index + 1 < fields.count:
                entries.append(NameStatusEntry(status: .modified, path: fields[index + 1], oldPath: nil))
                index += 2
            default:
                index += 1
            }
        }
        return entries
    }
}
