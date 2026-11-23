import Foundation
import PercolatorProtocol

/// One file's diff as the transcript draws it: a header (`path`), its lines, and what Copy puts on the pasteboard.
public struct DiffBlock: Equatable, Sendable {
    public let path: String?
    public let lines: [DiffLine]
    public init(path: String?, lines: [DiffLine]) {
        self.path = path
        self.lines = lines
    }

    /// Whether the gutter shows file line numbers (only a block parsed from hunks has them).
    public var hasNumbers: Bool { lines.contains { $0.oldNumber != nil || $0.newNumber != nil } }

    /// The diff as unified text: `+`/`-`/space lines, hunk headers between hunks, the no-newline marker as is.
    public var copyText: String {
        lines.map { line in
            switch line.kind {
            case .added: "+" + line.text
            case .removed: "-" + line.text
            case .context: " " + line.text
            case .hunk, .note: line.text
            }
        }.joined(separator: "\n")
    }

    /// The header's path: relative to `root` when under it, else as given.
    public func displayPath(root: String?) -> String? {
        guard let path else { return nil }
        guard let root, let relative = Self.relative(path, to: root) else { return path.isEmpty ? nil : Self.standardized(path) }
        return relative
    }

    /// Whether Open in Diff Pane applies: the path is under `root`.
    public func isUnder(root: String?) -> Bool {
        guard let path, let root else { return false }
        return Self.relative(path, to: root) != nil
    }

    private static func standardized(_ path: String) -> String {
        path.hasPrefix("/") ? URL(fileURLWithPath: path).standardized.path : path
    }

    /// `standardized`, with the macOS firmlinks `/private/{tmp,var,etc}` read as `/{tmp,var,etc}` (one folder, two names).
    private static func comparable(_ path: String) -> String {
        let path = standardized(path)
        for folder in ["tmp", "var", "etc"] where path == "/private/" + folder || path.hasPrefix("/private/" + folder + "/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// `path` below `root` (both absolute, `..` resolved textually); nil when outside it or equal to it.
    private static func relative(_ path: String, to root: String) -> String? {
        guard path.hasPrefix("/"), root.hasPrefix("/") else { return nil }
        let full = comparable(path)
        let base = comparable(root)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard full.hasPrefix(prefix), full.count > prefix.count else { return nil }
        return String(full.dropFirst(prefix.count))
    }
}

/// A unified diff's text (`@@ -a,b +c,d @@` hunks) as `DiffLine`s with file line numbers.
public enum UnifiedDiff {
    /// Lines of every hunk after the `---`/`+++` header; a dimmed `hunk` row (the `@@` line) before each hunk but the
    /// first. A `\ No newline at end of file` marker is an unnumbered `note`. Text without a valid hunk header: none.
    public static func parse(_ text: String) -> [DiffLine] {
        var result: [DiffLine] = []
        var inHunk = false
        var seenHunk = false
        var oldNumber = 0
        var newNumber = 0
        let pieces = splitLines(text)
        for (index, line) in pieces.enumerated() {
            if line.hasPrefix("@@") {
                guard let start = hunkStarts(line) else {
                    inHunk = false
                    continue
                }
                if seenHunk { result.append(DiffLine(kind: .hunk, text: line)) }
                seenHunk = true
                inHunk = true
                (oldNumber, newNumber) = start
                continue
            }
            guard inHunk else { continue }
            // The empty piece after a final line terminator isn't a line.
            if line.isEmpty, index == pieces.count - 1 { continue }
            let body = String(line.unicodeScalars.dropFirst())
            switch line.unicodeScalars.first {
            case "-":
                result.append(DiffLine(kind: .removed, text: body, oldNumber: oldNumber))
                oldNumber += 1
            case "+":
                result.append(DiffLine(kind: .added, text: body, newNumber: newNumber))
                newNumber += 1
            case "\\":
                result.append(DiffLine(kind: .note, text: line))
            default: // " ", or an empty context line a tool stripped its space from
                result.append(DiffLine(kind: .context, text: body, oldNumber: oldNumber, newNumber: newNumber))
                oldNumber += 1
                newNumber += 1
            }
        }
        return result
    }

    /// Split at `\n`, `\r\n` and a lone `\r` only: on scalars (as Characters "\r\n" is one grapheme), never at form feed,
    /// VT, U+0085 or U+2028.
    static func splitLines(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = String.UnicodeScalarView()
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                if !previousWasCR { pieces.append(String(current)); current = .init() }
                previousWasCR = false
                continue
            }
            if scalar == "\r" {
                pieces.append(String(current))
                current = .init()
                previousWasCR = true
                continue
            }
            current.append(scalar)
            previousWasCR = false
        }
        pieces.append(String(current))
        return pieces
    }

    /// `@@ -a[,b] +c[,d] @@ section`: the old and new start lines; nil for anything else.
    private static func hunkStarts(_ line: String) -> (Int, Int)? {
        let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
        guard parts.count >= 4, parts[0] == "@@", parts[1].hasPrefix("-"), parts[2].hasPrefix("+"), parts[3] == "@@" else { return nil }
        func start(_ part: Substring) -> Int? { part.dropFirst().split(separator: ",", omittingEmptySubsequences: false).first.flatMap { Int($0) } }
        guard let old = start(parts[1]), let new = start(parts[2]) else { return nil }
        return (old, new)
    }

    /// The blocks an Edit, MultiEdit, Write or Codex `fileChange` call draws; empty for other tools or no content.
    public static func blocks(for tool: ToolRow) -> [DiffBlock] {
        if tool.name == "fileChange" {
            return (tool.input["changes"]?.arrayValue ?? []).compactMap { change in
                let diff = change["diff"]?.stringValue ?? ""
                let lines: [DiffLine]
                switch change["kind"]?.stringValue {
                case "add": lines = EditDiff.lines(old: "", new: withoutFinalNewline(diff))
                case "delete": lines = EditDiff.lines(old: withoutFinalNewline(diff), new: "")
                default: lines = parse(diff)
                }
                return lines.isEmpty ? nil : DiffBlock(path: change["path"]?.stringValue, lines: lines)
            }
        }
        guard let lines = EditDiff.lines(for: tool), !lines.isEmpty else { return [] }
        return [DiffBlock(path: ToolFile.path(of: tool), lines: lines)]
    }

    private static func withoutFinalNewline(_ text: String) -> String {
        text.hasSuffix("\n") ? String(text.dropLast()) : text
    }
}
