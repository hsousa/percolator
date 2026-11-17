import Foundation

/// A streaming reply's blocks (#553, ADR 0009), parsed incrementally: text up to the last block boundary is parsed
/// once per chunk and kept; each update parses only the tail after it, closed by `MarkdownTail`.
///
/// A boundary is a blank line outside a fence followed by a line that starts a new top-level block for sure: not
/// indented (list continuation, indented code) and not a list marker or digit (the next item of a loose list).
/// No boundary inside a fence or an HTML block that spans blank lines (`<!--`, `<pre>`, …); a link reference
/// definition turns chunking off for the text (a definition resolves links in every chunk).
/// Prose meeting prose across a boundary joins as one parse of the whole text would (`AgentMarkdown.joined`), so the
/// finished stream is exactly the finished render and the row does not jump when streaming ends.
/// A stream only appends: a text that changed in its first `checkedHead` bytes or in the scanned lines not yet
/// kept starts over; kept chunks past the head are not compared again (per-update cost stays with the tail).
/// Not thread-safe: one per streaming row, one caller at a time (`MarkdownBlock` on main; layouts behind a `Mutex` in
/// `TranscriptPieceCache`).
final class StreamingMarkdown {
    private var text = ""
    private var result: [AgentMarkdownBlock] = []
    /// UTF-8 offset up to which whole lines have been scanned.
    private var scanned = 0
    /// UTF-8 offset up to which the text is parsed into `stable`.
    private var stableEnd = 0
    private var stable: [AgentMarkdownBlock] = []
    private var fence: MarkdownFence?
    /// UTF-8 offset just past the last blank line scanned outside a fence, until a line confirms or cancels it.
    private var blankEnd: Int?
    /// The last boundary found in this update (UTF-8 offset), committed once the update's lines are scanned.
    private var boundary: Int?
    /// The end marker of an open HTML block that runs across blank lines (lowercased).
    private var htmlEnd: String?
    /// False once a link reference definition is seen: the whole text is the tail.
    private var chunking = true

    /// Bytes at the start of the text compared on every update, to notice a different text.
    static let checkedHead = 256

    /// Chunks parsed into the kept blocks.
    private(set) var chunkParses = 0
    /// Tails parsed.
    private(set) var tailParses = 0
    /// UTF-8 length of the last tail parsed.
    private(set) var lastTailLength = 0
    /// Whether the last whole non-blank line of the text closed a fenced code block (indented at most 3 spaces, as
    /// cmark closes one): that block is done. A closer still on its line (it may grow into content), an open fence, a
    /// fence the scan doesn't see (in a quote), a closer cmark may not take (indented 4+: a list's fence) or any other
    /// last block: not (#738 keeps such a block plain while it is last). The line being written doesn't count: a
    /// held-back marker (`-`) leaves the code block last.
    private(set) var endsAfterClosedFence = false

    func blocks(for new: String) -> [AgentMarkdownBlock] {
        let bytes = new.utf8
        if bytes.count == text.utf8.count, new == text { return result }
        if !extendsScannedText(new) { reset() }
        text = new

        var lineStart = bytes.index(bytes.startIndex, offsetBy: scanned)
        while let newline = bytes[lineStart...].firstIndex(of: UInt8(ascii: "\n")) {
            let next = bytes.index(after: newline)
            scan(new[lineStart ..< newline], end: bytes.distance(from: bytes.startIndex, to: next))
            lineStart = next
        }
        scanned = bytes.distance(from: bytes.startIndex, to: lineStart)
        if fence == nil, htmlEnd == nil, Self.isReferenceDefinition(new[lineStart...]) { stopChunking() }
        // The line being written confirms a boundary as soon as its first character is known.
        if let blankEnd, lineStart < new.endIndex, Self.startsTopLevelBlock(new[lineStart]) { boundary = blankEnd }
        // Everything up to the last boundary found is parsed as one chunk.
        if chunking, let boundary { commit(upTo: boundary) }
        boundary = nil

        let tail = String(new[bytes.index(bytes.startIndex, offsetBy: stableEnd)...])
        lastTailLength = tail.utf8.count
        tailParses += 1
        result = AgentMarkdown.joined(stable, AgentMarkdown.parse(MarkdownTail.close(tail), imageScheme: nil))
        return result
    }

    /// Whether `new` is an older text of this stream: a strict prefix of the last text (a stale build of an earlier
    /// version). Parsing it here would start the stream over.
    func isAhead(of new: String) -> Bool {
        text.utf8.count > new.utf8.count && text.utf8.starts(with: new.utf8)
    }

    /// The blocks last streamed if they were for `finished` (the stream ended on exactly that text), without parsing:
    /// what the row keeps showing until the finished parse lands (#629). Nil otherwise.
    func lastBlocks(for finished: String) -> [AgentMarkdownBlock]? {
        guard !result.isEmpty, finished.utf8.count == text.utf8.count, finished == text else { return nil }
        return result
    }

    private func reset() {
        text = ""
        scanned = 0
        stableEnd = 0
        stable = []
        fence = nil
        blankEnd = nil
        htmlEnd = nil
        chunking = true
        endsAfterClosedFence = false
    }

    /// Whether `new` keeps the scanned text: same head, same scanned lines past the kept chunks.
    private func extendsScannedText(_ new: String) -> Bool {
        let old = text.utf8
        let bytes = new.utf8
        guard bytes.count >= scanned else { return false }
        func same(_ from: Int, _ to: Int) -> Bool {
            to <= from || bytes.dropFirst(from).prefix(to - from).elementsEqual(old.dropFirst(from).prefix(to - from))
        }
        return same(0, min(Self.checkedHead, scanned)) && same(max(stableEnd, min(Self.checkedHead, scanned)), scanned)
    }

    private func stopChunking() {
        chunking = false
        stable = []
        stableEnd = 0
    }

    /// One whole line (without its newline) ending at UTF-8 offset `end` (past the newline).
    private func scan(_ line: Substring, end: Int) {
        if let open = fence {
            if open.isClosed(by: line) {
                fence = nil
                endsAfterClosedFence = line.prefix { $0 == " " }.count <= 3
            }
            return
        }
        if let marker = htmlEnd {
            if line.lowercased().contains(marker) { htmlEnd = nil }
            return
        }
        if line.allSatisfy(\.isWhitespace) {
            blankEnd = end
            return
        }
        endsAfterClosedFence = false
        if Self.isReferenceDefinition(line) { stopChunking() }
        if let blankEnd, let first = line.first, Self.startsTopLevelBlock(first) { boundary = blankEnd }
        blankEnd = nil
        fence = MarkdownFence(opening: line)
        if fence == nil { htmlEnd = Self.htmlBlockEnd(opening: line) }
    }

    /// A link reference definition's line (`[label]: destination`, indented at most 3 spaces).
    static func isReferenceDefinition(_ line: Substring) -> Bool {
        let indent = line.prefix { $0 == " " }.count
        let body = line.dropFirst(indent)
        guard indent <= 3, body.first == "[", let close = body.firstIndex(of: "]"), close > body.index(after: body.startIndex) else {
            return false
        }
        return body[body.index(after: close)...].first == ":"
    }

    /// The end marker of an HTML block opened by `line` that runs across blank lines (CommonMark types 1-5), nil if
    /// `line` opens none or closes it too.
    static func htmlBlockEnd(opening line: Substring) -> String? {
        let indent = line.prefix { $0 == " " }.count
        let body = line.dropFirst(indent).lowercased()
        guard indent <= 3, body.hasPrefix("<") else { return nil }
        var end: String?
        for tag in ["pre", "script", "style", "textarea"] where body.hasPrefix("<" + tag) {
            let after = body.dropFirst(tag.count + 1).first
            if after == nil || after == ">" || after?.isWhitespace == true { end = "</\(tag)>" }
        }
        if body.hasPrefix("<!--") {
            end = "-->"
        } else if body.hasPrefix("<?") {
            end = "?>"
        } else if body.hasPrefix("<![cdata[") {
            end = "]]>"
        } else if body.hasPrefix("<!"), body.dropFirst(2).first?.isLetter == true {
            end = ">"
        }
        guard let end else { return nil }
        return body.dropFirst(2).contains(end) ? nil : end
    }

    private func commit(upTo end: Int) {
        let bytes = text.utf8
        let chunk = text[bytes.index(bytes.startIndex, offsetBy: stableEnd) ..< bytes.index(bytes.startIndex, offsetBy: end)]
        if !chunk.allSatisfy(\.isWhitespace) {
            stable = AgentMarkdown.joined(stable, AgentMarkdown.parse(String(chunk), imageScheme: nil))
            chunkParses += 1
        }
        stableEnd = end
        blankEnd = nil
    }

    /// Whether a line starting with `first` after a blank line begins a block that is parsed the same apart:
    /// not indented and no list marker (or digit that may become one).
    static func startsTopLevelBlock(_ first: Character) -> Bool {
        !" \t-*+0123456789".contains(first)
    }
}

/// A fenced code block's opening run (3+ backticks or tildes). Any indent: a fence nested in a list item is indented
/// past 3 spaces, and an indented code line that looks like one is code either way (no inline markup, no boundary).
struct MarkdownFence: Equatable {
    let character: Character
    let count: Int

    init?(opening line: Substring) {
        let body = line.drop { $0 == " " }
        guard let first = body.first, first == "`" || first == "~" else { return nil }
        let run = body.prefix { $0 == first }.count
        guard run >= 3, first == "~" || !body.dropFirst(run).contains("`") else { return nil }
        character = first
        count = run
    }

    func isClosed(by line: Substring) -> Bool {
        let body = line.drop { $0 == " " }
        let run = body.prefix { $0 == character }.count
        return run >= count && body.dropFirst(run).allSatisfy(\.isWhitespace)
    }
}

/// Closes a streaming reply's unfinished end so it parses as it is heading (#553): inside an open fence nothing (the
/// parser ends it at the end of the text); in the last block, open code spans, emphasis, strikethrough and links are closed inside out, an opener with
/// nothing after it yet is dropped, and a last line that is only a block marker (`-`, `1.`, `#`, `---`) is held back.
/// Spans left open in earlier blocks stay literal, as the finished render shows them.
enum MarkdownTail {
    static func close(_ tail: String) -> String {
        var lines = tail.split(separator: "\n", omittingEmptySubsequences: false)
        var fence: MarkdownFence?
        for line in lines {
            if let open = fence { if open.isClosed(by: line) { fence = nil } } else { fence = MarkdownFence(opening: line) }
        }
        if fence != nil { return tail }

        if let last = lines.last, isLoneMarker(last) {
            lines.removeLast()
            return close(lines.joined(separator: "\n"))
        }

        // The last block's first line: after a blank line, a fence or a heading, or a line opening a block itself.
        var start = 0
        for index in lines.indices {
            let line = lines[index]
            let complete = index < lines.count - 1
            if let open = fence {
                if open.isClosed(by: line) { fence = nil }
                start = index + 1
            } else if let opened = MarkdownFence(opening: line) {
                fence = opened
                start = index + 1
            } else if complete && line.allSatisfy(\.isWhitespace) {
                start = index + 1
            } else if opensBlock(line) || (index > 0 && isHeading(lines[index - 1])) {
                start = index
            }
        }
        guard start < lines.count else { return tail }
        let closed = closeInline(Array(lines[start...].joined(separator: "\n")))
        return start == 0 ? closed : lines[..<start].joined(separator: "\n") + "\n" + closed
    }

    /// One block's text with its open inline constructs closed.
    private static func closeInline(_ chars: [Character]) -> String {
        var scanner = InlineScanner(chars: chars)
        scanner.scan()
        return scanner.closed()
    }

    /// An inline construct still open in `InlineScanner`.
    private struct Opener {
        enum Kind { case delimiter(Character), link }
        let kind: Kind
        let at: Int
        var length: Int

        var isLink: Bool { if case .link = kind { true } else { false } }
    }

    /// Scans one block's inline markup, keeping what is still open at its end.
    private struct InlineScanner {
        let chars: [Character]
        var stack: [Opener] = []
        var code: Opener?
        var inDestination = false
        var bracketAtEnd = false
        var index = 0

        init(chars: [Character]) { self.chars = chars }

        func run(at start: Int) -> Int {
            var end = start
            while end < chars.count, chars[end] == chars[start] { end += 1 }
            return end - start
        }

        mutating func scan() {
            while index < chars.count {
                let char = chars[index]
                if let open = code {
                    let length = char == "`" ? run(at: index) : 1
                    if char == "`", length == open.length { code = nil }
                    index += length
                } else if inDestination {
                    if char == ")" { inDestination = false }
                    index += 1
                } else {
                    switch char {
                    case "\\": index += 2
                    case "`":
                        let length = run(at: index)
                        code = Opener(kind: .delimiter("`"), at: index, length: length)
                        index += length
                    case "*", "_", "~": delimiter(char)
                    case "!" where index + 1 < chars.count && chars[index + 1] == "[":
                        stack.append(Opener(kind: .link, at: index, length: 2))
                        index += 2
                    case "[":
                        stack.append(Opener(kind: .link, at: index, length: 1))
                        index += 1
                    case "]": closeBracket()
                    default: index += 1
                    }
                }
            }
        }

        /// An emphasis or strikethrough run: closes the nearest matching opener outside a link, else opens.
        mutating func delimiter(_ char: Character) {
            let length = run(at: index)
            defer { index += length }
            if char == "~" && length > 2 { return }
            let before: Character? = index > 0 ? chars[index - 1] : nil
            let after: Character? = index + length < chars.count ? chars[index + length] : nil
            var canClose = before.map { !$0.isWhitespace } ?? false
            // At the very end: an opener being written.
            var canOpen = after.map { !$0.isWhitespace } ?? true
            if char == "_" {
                if let after, after.isLetter || after.isNumber { canClose = false }
                if let before, before.isLetter || before.isNumber { canOpen = false }
            }
            let match = stack.lastIndex { if case .delimiter(char) = $0.kind { true } else { false } }
            if canClose, let match, !stack[match...].contains(where: \.isLink) {
                // Openers between the pair stay literal.
                stack.removeSubrange(stack.index(after: match)...)
                if stack[match].length <= length { stack.remove(at: match) } else { stack[match].length -= length }
            } else if canOpen {
                stack.append(Opener(kind: .delimiter(char), at: index, length: length))
            }
        }

        /// `]`: ends the innermost link text; `](` starts its destination.
        mutating func closeBracket() {
            defer { index += 1 }
            guard let link = stack.lastIndex(where: \.isLink) else { return }
            let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil
            let label = String(chars[(stack[link].at + stack[link].length) ..< index])
            stack.removeSubrange(link...)
            if next == "(" {
                inDestination = true
                index += 1
            } else if next == nil, !["", " ", "x", "X"].contains(label) {
                // `[text]` heading for its destination (a task box `[ ]`/`[x]` is not).
                bracketAtEnd = true
            }
        }

        /// The text with what is open closed inside out; an opener with nothing after it is dropped instead.
        func closed() -> String {
            guard code != nil || inDestination || bracketAtEnd || !stack.isEmpty else { return String(chars) }
            var end = chars.count
            func trim() { while end > 0, chars[end - 1].isWhitespace { end -= 1 } }
            trim()
            var closers = ""
            if bracketAtEnd { closers += "()" }
            if inDestination { closers += ")" }
            if let open = code {
                if open.at + open.length >= end { end = open.at; trim() } else { closers += String(repeating: "`", count: open.length) }
            }
            for open in stack.reversed() {
                if closers.isEmpty && open.at + open.length >= end {
                    end = open.at
                    trim()
                    continue
                }
                switch open.kind {
                case .delimiter(let char): closers += String(repeating: char, count: open.length)
                case .link: closers += "]()"
                }
            }
            return String(chars[..<end]) + closers
        }
    }

    /// A line that starts a block of its own: a list item, heading, quote or table row.
    private static func opensBlock(_ line: Substring) -> Bool {
        let body = line.drop { $0 == " " || $0 == "\t" }
        guard let first = body.first else { return false }
        if first == "#" || first == ">" || first == "|" { return true }
        if "-*+".contains(first) { return body.dropFirst().first.map { $0 == " " || $0 == "\t" } ?? true }
        let digits = body.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 9 else { return false }
        let rest = body.dropFirst(digits.count)
        guard let mark = rest.first, mark == "." || mark == ")" else { return false }
        return rest.dropFirst().first.map { $0 == " " || $0 == "\t" } ?? true
    }

    private static func isHeading(_ line: Substring) -> Bool {
        let body = line.drop { $0 == " " }
        let hashes = body.prefix { $0 == "#" }.count
        guard (1 ... 6).contains(hashes) else { return false }
        return body.dropFirst(hashes).first.map { $0 == " " || $0 == "\t" } ?? true
    }

    /// A line of only a block marker: a bullet, an ordered marker, heading hashes, or a rule / setext underline run.
    private static func isLoneMarker(_ line: Substring) -> Bool {
        let body = line.trimmingCharacters(in: .whitespaces)
        guard let first = body.first else { return false }
        if body.count == 1 && "-*+".contains(first) { return true }
        if body.allSatisfy({ $0 == "#" }) { return body.count <= 6 }
        if "-=*_".contains(first) && body.allSatisfy({ $0 == first }) { return true }
        let digits = body.prefix(while: \.isNumber)
        let mark = body.dropFirst(digits.count)
        return !digits.isEmpty && digits.count <= 9 && (mark == "." || mark == ")")
    }
}
