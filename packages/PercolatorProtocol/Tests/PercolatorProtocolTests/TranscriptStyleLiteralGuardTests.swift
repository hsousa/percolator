import Foundation
import Testing

/// The transcript's radii, opacities and mark sizes live in ONE source, `TranscriptStyle` on `BaseTokens` (#1438): a row
/// picks an archetype, never a number (#1444); the diff vocabulary both the transcript and the diff tab draw lives in
/// `DiffMarks` (#1448). Scans PercolatorUI's `Agent/`, `Diff/` and `Files/` (comments and strings skipped) for a number
/// other than 0 or 1 (hidden, shown) where a radius, opacity or mark size is given: `.opacity(…)`, `.cornerRadius(…)`,
/// `withAlphaComponent(…)`, `setAlpha(…)`, a `cornerRadius:`/`radius:`/`opacity:`/`alpha:`/`pointSize:`… argument, or
/// a `…Radius`/`…Opacity`/`…Alpha`/mark-size name assigned. `allowed` holds the genuine exceptions, each with its reason;
/// an entry that matches nothing fails, so the list never outlives its code. Scans the repo via `#filePath`.
@Suite(.timeLimit(.minutes(1))) struct TranscriptStyleLiteralGuardTests {
    static let base = "packages/PercolatorUI/Sources/PercolatorUI"
    /// The scanned folders under `base`.
    static let roots = ["Agent", "Diff", "Files"]
    /// The style source itself: its numbers are the point.
    static let styleSource = "TranscriptStyle.swift"

    /// A genuine exception: `file` (relative to `base`) and a snippet of the flagged line; `line` nil = the whole file.
    struct Allowed {
        let file: String
        let line: String?
        let reason: String
    }

    static let allowed: [Allowed] = [
        // Not transcript rows: the composer and its chrome, popovers, banners and pills over the transcript.
        Allowed(file: "Agent/Composer.swift", line: nil, reason: "composer field: glass capsule, not a transcript row"),
        Allowed(file: "Agent/ComposerToolbar.swift", line: nil, reason: "composer toolbar chips and controls"),
        Allowed(file: "Agent/Attachments/AttachmentCard.swift", line: nil, reason: "composer attachment card"),
        Allowed(file: "Agent/Attachments/AttachmentStrip.swift", line: nil, reason: "composer attachment strip"),
        Allowed(file: "Agent/Attachments/AttachmentThumbnail.swift", line: nil, reason: "composer attachment thumbnail"),
        Allowed(file: "Agent/Attachments/AttachmentTile.swift", line: nil,
                reason: "attachment tiles and chips: the composer's (the prompt bubble's drawn twin is TranscriptAttachmentTiles)"),
        Allowed(file: "Agent/Attachments/ComposerChipImage.swift", line: nil, reason: "composer field's inline attachment chip"),
        Allowed(file: "Agent/Attachments/ComposerChipImage+iOS.swift", line: nil, reason: "composer field's inline attachment chip"),
        Allowed(file: "Agent/PromptTokenRuns.swift", line: nil, reason: "composer field's token chips"),
        Allowed(file: "Agent/SlashCommandPopover.swift", line: nil, reason: "slash command popover over the composer"),
        Allowed(file: "Agent/UsagePopover.swift", line: nil, reason: "usage popover: bar chart geometry"),
        Allowed(file: "Agent/ModelProblemBanner.swift", line: nil, reason: "banner above the composer"),
        Allowed(file: "Agent/JumpToLatestPill.swift", line: nil, reason: "floating pill over the transcript: material and shadow"),
        Allowed(file: "Agent/BubbleSchedule.swift", line: nil, reason: "the thinking bubbles' animation curve, not a style"),
        Allowed(file: "Agent/MessageActions/MessageToolbar.swift", line: nil,
                reason: "hover/focus toolbar over a message: system-like buttons and focus ring"),
        // Prose and the prompt bubble keep their own shape (#1025 decisions).
        Allowed(file: "Agent/PromptBubbleMetrics.swift", line: "cornerRadius = 16", reason: "the prompt bubble's own shape"),
        Allowed(file: "Agent/QueuedPromptView.swift", line: "opacity = 0.55", reason: "a queued prompt's bubble, dimmed"),
        Allowed(file: "Agent/Markdown/ProseText.swift", line: nil,
                reason: "prose: inline code chips (`ChipRects`, the drawn rows' too) and the quote bar"),
        Allowed(file: "Agent/Transcript/Core/TranscriptPalette.swift", line: "opacity: 0.5",
                reason: "the colour source: the quote bar and `quaternaryHalf` specs"),
        // Pictures, highlights and diffs: no archetype draws them.
        Allowed(file: "Agent/FileLinks/InlineFileImage.swift", line: "cornerRadius: 8", reason: "an inline picture's corners"),
        Allowed(file: "Agent/Transcript/Core/TranscriptRowPainter.swift", line: "imageCornerRadius = 8.0",
                reason: "a drawn picture's corners (InlineFileImage's twin)"),
        Allowed(file: "Agent/Transcript/TranscriptAttachmentTiles.swift", line: nil,
                reason: "the prompt bubble's drawn attachment tiles: AttachmentTile's twin"),
        Allowed(file: "Agent/ToolLine.swift", line: "placeholderMarkSize = 48.0",
                reason: "a picture result's placeholder symbol, not a line mark"),
        Allowed(file: "Agent/Transcript/TranscriptCollection.swift", line: nil,
                reason: "jump-to-message highlight (iOS): selection chrome over a row"),
        Allowed(file: "Agent/Transcript/TranscriptTable+Highlight.swift", line: nil,
                reason: "jump-to-message highlight (Mac): selection chrome over a row"),
        Allowed(file: "Agent/TranscriptLayout/CardRowLayout.swift", line: "pointSize: prose * 0.8",
                reason: "a record answer's arrow: sized to the prose it leads, not a mark"),
        // The diff tab (#1448): only what the transcript never draws. Marks, wash and counts come from `DiffMarks`.
        Allowed(file: "Diff/DiffFileView.swift", line: ".background(.quaternary.opacity(0.4))",
                reason: "the diff tab's hunk band (the transcript dims a hunk's range as text)"),
        Allowed(file: "Diff/DiffFileView.swift", line: "with: .style(.quaternary.opacity(0.4))",
                reason: "the diff tab's hunk band, drawn behind a long file's rows"),
        Allowed(file: "Diff/DiffFileView.swift", line: ".opacity(0.35)",
                reason: "the diff tab's word emphasis inside a changed line (the transcript has none)"),
        Allowed(file: "Diff/DiffCardView.swift", line: "opacity(0.5), in: RoundedRectangle(cornerRadius: 4)",
                reason: "a collapsed card's reason chip (generated, too large…)"),
        Allowed(file: "Diff/DiffCardView.swift", line: "opacity(isViewed ? 0.75 : 1)", reason: "a viewed card, dimmed"),
        Allowed(file: "Diff/DiffImageCard.swift", line: "opacity(0.4), in: RoundedRectangle(cornerRadius: 6)",
                reason: "an image diff's preview tile"),
        Allowed(file: "Diff/DiffFileChangesView.swift", line: "radius: CGFloat = 6", reason: "the diff tab's file card frame"),
        Allowed(file: "Diff/DiffSurfaceView.swift", line: "radius: CGFloat = 6", reason: "the diff tab's card header frame"),
        Allowed(file: "Diff/DiffSurfaceView.swift", line: ".shadow(radius: 8)", reason: "the narrow-width navigator overlay's shadow"),
        Allowed(file: "Diff/DiffNavigatorView.swift", line: "opacity(viewed ? 0.55 : 1)", reason: "a viewed file, dimmed"),
        Allowed(file: "Diff/DiffNavigatorView.swift", line: "Color.accentColor.opacity(0.15)",
                reason: "the navigator's current file: list selection chrome"),
        // Files and the editor: list rows and editor chrome, not transcript rows.
        Allowed(file: "Files/FileTreeRow.swift", line: "opacity(row.ignored ? 0.7 : 1)", reason: "an ignored file, dimmed"),
        Allowed(file: "Files/Preview/FilePreviewSurface.swift", line: "Color.accentColor.opacity(",
                reason: "a preview toolbar toggle's on state"),
        Allowed(file: "Files/Editor/EditorTextView+iOS.swift", line: "withAlphaComponent(0.08)",
                reason: "the editor's caret line (iOS)"),
        Allowed(file: "Files/Editor/EditorTextView+macOS.swift", line: "withAlphaComponent(0.08)",
                reason: "the editor's caret line (Mac)"),
        Allowed(file: "Files/Editor/EditorChrome.swift", line: "tint.opacity(0.14)", reason: "the preview notice banner's tint"),
        Allowed(file: "Files/Editor/SaveCopySheet.swift", line: "cornerRadius: 6", reason: "a sheet's text field frame"),
    ]

    struct Finding: Equatable, CustomStringConvertible {
        let file: String
        let line: Int
        let text: String
        var description: String { "\(file):\(line): \(text)" }
    }

    // MARK: Scanning

    // Swift Regex isn't Sendable: built per call. Simple word boundaries: Unicode ones join `a.b` into one word.
    /// `.opacity(`, `.cornerRadius(`, `withAlphaComponent(`, `setAlpha(`: the whole argument list.
    static func callTrigger() throws -> Regex<AnyRegexOutput> {
        try Regex(#"\.(opacity|cornerRadius)\(|\b(withAlphaComponent|setAlpha)\("#).wordBoundaryKind(.simple)
    }

    /// An argument label: its expression up to the next `,` or the closing bracket.
    static func labelTrigger() throws -> Regex<AnyRegexOutput> {
        try Regex(#"\b(cornerRadius|radius|xRadius|yRadius|cornerWidth|cornerHeight|opacity|alpha|pointSize)\s*:(?!:)"#)
            .wordBoundaryKind(.simple)
    }

    /// A style-named value assigned: the rest of the line.
    static func assignmentTrigger() throws -> Regex<AnyRegexOutput> {
        try Regex(#"\b\w*(Radius|radius|Opacity|opacity|Alpha|alpha|MarkSize|markSize|MarkSlot|markSlot|MarkGap|markGap|GlyphSize|glyphSize|IconSize|iconSize|IconSlot|iconSlot)\s*(:\s*[\w.]+\s*)?=(?!=)"#)
            .wordBoundaryKind(.simple)
    }

    /// 1-based lines holding a style literal, once each.
    static func scan(_ source: String) throws -> [Int] {
        let stripped = strip(source)
        let chars = Array(stripped)
        var lines = Set<Int>()
        func check(_ regex: Regex<AnyRegexOutput>, call: Bool) {
            for match in stripped.matches(of: regex) {
                let start = stripped.distance(from: stripped.startIndex, to: match.range.upperBound)
                let expression = Self.expression(chars, from: start, call: call)
                guard hasStyleLiteral(expression) else { continue }
                lines.insert(chars[..<start].filter { $0 == "\n" }.count + 1)
            }
        }
        check(try callTrigger(), call: true)
        check(try labelTrigger(), call: false)
        check(try assignmentTrigger(), call: false)
        return lines.sorted()
    }

    /// `source` with comments and string literals blanked (newlines kept, so lines still count).
    static func strip(_ source: String) -> String {
        let chars = Array(source)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var index = 0
        func blank(until end: Int) {
            while index < min(end, chars.count) {
                out.append(chars[index] == "\n" ? "\n" : " ")
                index += 1
            }
        }
        func starts(_ token: String, at position: Int) -> Bool {
            let token = Array(token)
            return position + token.count <= chars.count && Array(chars[position..<position + token.count]) == token
        }
        while index < chars.count {
            if starts("//", at: index) {
                var end = index
                while end < chars.count, chars[end] != "\n" { end += 1 }
                blank(until: end)
            } else if starts("/*", at: index) {
                var end = index + 2
                while end < chars.count, !starts("*/", at: end) { end += 1 }
                blank(until: end + 2)
            } else if starts("\"\"\"", at: index) {
                var end = index + 3
                while end < chars.count, !starts("\"\"\"", at: end) { end += chars[end] == "\\" ? 2 : 1 }
                blank(until: end + 3)
            } else if chars[index] == "\"" {
                var end = index + 1
                while end < chars.count, chars[end] != "\"", chars[end] != "\n" { end += chars[end] == "\\" ? 2 : 1 }
                blank(until: end + 1)
            } else {
                out.append(chars[index])
                index += 1
            }
        }
        return String(out)
    }

    /// A call's arguments (`call`), else an expression (from its first token, which may be on the next line) ending at
    /// a top-level `,`, closing bracket or newline.
    static func expression(_ chars: [Character], from position: Int, call: Bool) -> String {
        var start = position
        while start < chars.count, chars[start].isWhitespace { start += 1 }
        var depth = 0
        var index = start
        while index < chars.count {
            switch chars[index] {
            case "(", "[", "{": depth += 1
            case ")", "]", "}":
                if depth == 0 { return String(chars[start..<index]) }
                depth -= 1
            case "," where depth == 0 && !call, "\n" where depth == 0 && !call:
                return String(chars[start..<index])
            default: break
            }
            index += 1
        }
        return String(chars[start..<index])
    }

    /// A number literal other than 0 or 1 (`Spacing.s`, `x2`, `0x1F` are no literal), nor a halving `/ 2` (a capsule's
    /// radius is its height's half: geometry, not style).
    static func hasStyleLiteral(_ expression: String) -> Bool {
        let chars = Array(expression)
        var index = 0
        while index < chars.count {
            guard chars[index].isNumber, index == 0 || !(chars[index - 1].isLetter || chars[index - 1] == "_"
                || chars[index - 1] == "." || chars[index - 1].isNumber) else {
                index += 1
                continue
            }
            var end = index
            while end < chars.count, chars[end].isNumber || chars[end] == "_" { end += 1 }
            if end + 1 < chars.count, chars[end] == ".", chars[end + 1].isNumber {
                end += 1
                while end < chars.count, chars[end].isNumber || chars[end] == "_" { end += 1 }
            }
            let isWord = end < chars.count && (chars[end].isLetter || chars[end] == "_")
            let halving = chars[..<index].last { !$0.isWhitespace } == "/"
            if !isWord, let value = Double(String(chars[index..<end]).replacingOccurrences(of: "_", with: "")),
               value != 0, value != 1, !(halving && value == 2) {
                return true
            }
            index = end
        }
        return false
    }

    // MARK: The tree

    /// Every Swift file under `roots` but the style source: (path relative to `base`, contents).
    static func sources() throws -> [(file: String, source: String)] {
        let base = AgentsDocSizeGuardTests.repoRoot.appending(path: Self.base)
        let urls = roots.flatMap { root in
            let walker = FileManager.default.enumerator(at: base.appending(path: root), includingPropertiesForKeys: nil)
            return (walker?.allObjects as? [URL] ?? []).filter {
                $0.pathExtension == "swift" && $0.lastPathComponent != styleSource
            }
        }
        let prefix = base.standardizedFileURL.path + "/"
        return try urls.map { url in
            (String(url.standardizedFileURL.path.dropFirst(prefix.count)), try String(contentsOf: url, encoding: .utf8))
        }.sorted { $0.file < $1.file }
    }

    /// Every finding in `files`, with or without an allow-list entry.
    static func findings(in files: [(file: String, source: String)]) throws -> [Finding] {
        try files.flatMap { file, source in
            let lines = source.components(separatedBy: "\n")
            return try scan(source).map {
                Finding(file: file, line: $0, text: lines[$0 - 1].trimmingCharacters(in: .whitespaces))
            }
        }
    }

    static func isAllowed(_ finding: Finding, by entry: Allowed) -> Bool {
        entry.file == finding.file && (entry.line.map { finding.text.contains($0) } ?? true)
    }

    // MARK: Tests

    @Test func transcriptRowsDrawWithTheStyleSource() throws {
        let files = try Self.sources()
        for root in Self.roots {
            #expect(files.count { $0.file.hasPrefix(root + "/") } > 5, "\(root)/ moved? \(Self.base)")
        }
        let all = try Self.findings(in: files)
        let unallowed = all.filter { finding in !Self.allowed.contains { Self.isAllowed(finding, by: $0) } }
        for finding in unallowed {
            Issue.record("""
                a literal radius, opacity or mark size outside TranscriptStyle: pick an archetype value (PercolatorUI \
                AGENTS.md, Transcript) or add an allow-list entry with its reason: \(finding)
                """)
        }
    }

    @Test func everyAllowListEntryStillMatches() throws {
        let all = try Self.findings(in: Self.sources())
        let stale = Self.allowed.filter { entry in !all.contains { Self.isAllowed($0, by: entry) } }
        #expect(stale.isEmpty, "allow-list entries matching nothing (delete them): \(stale.map { "\($0.file) \($0.line ?? "*")" })")
        #expect(Self.allowed.allSatisfy { !$0.reason.isEmpty })
    }

    /// A transcript row, a diff tab view, a Files view.
    @Test(arguments: ["Agent/TranscriptCard.swift", "Diff/DiffFileView.swift", "Files/FilePreviewView.swift"])
    func aPlantedLiteralFails(in file: String) throws {
        var files = try Self.sources()
        let row = try #require(files.firstIndex { $0.file == file })
        files[row].source += "\nlet planted = RoundedRectangle(cornerRadius: 7).opacity(0.3)\n"
        let planted = try Self.findings(in: files).filter { finding in
            finding.file == file && !Self.allowed.contains { Self.isAllowed(finding, by: $0) }
        }
        #expect(planted.map(\.text) == ["let planted = RoundedRectangle(cornerRadius: 7).opacity(0.3)"])
    }

    // MARK: The scanner itself

    @Test func literalsAreFound() throws {
        let source = """
            RoundedRectangle(cornerRadius: 7)
            Color.primary.opacity(0.3)
            view.layer.cornerRadius = 8
            NSColor.red.withAlphaComponent(0.18)
            static let markSize = 20.0
            .opacity(isEnabled ? (pressed ? 0.8 : 1) : 0.4)
            context.setAlpha(0.55)
            var hoverOpacity: Double = 0.5
            .background(.red, in: .rect(cornerRadius:
                6))
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            SymbolSlot(name: n, rect: r, pointSize: size * 0.85)
            """
        let found = try Self.scan(source)
        #expect(found == [1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12], "found \(found)")
    }

    @Test func styleValuesHiddenShownCommentsAndStringsPass() throws {
        let source = """
            RoundedRectangle(cornerRadius: style.card.cornerRadius)
            Color.primary.opacity(style.card.hairlineOpacity)
            view.opacity(0).opacity(1)
            bubble.opacity = 0
            let opacity = dims ? Metrics.dimmedOpacity : 1
            if opacity == 0.5 {}
            // RoundedRectangle(cornerRadius: 4)
            /* .opacity(0.5)
               cornerRadius = 8 */
            let label = "cornerRadius: 4 .opacity(0.5)"
            let doc = \"\"\"
                cornerRadius: 4
                \"\"\"
            .frame(width: 20, height: 20)
            .transition(.opacity)
            Backdrop(rect: r, radius: 0, kind: k)
            func draw(opacity: Double, radius: CGFloat) {}
            .opacity(Spacing.s2)
            RoundedRectangle(cornerRadius: barHeight / 2)
            """
        #expect(try Self.scan(source).isEmpty)
    }

    @Test func aWholeFileEntryAllowsEveryLineAndALineEntryOnlyItsLine() {
        let finding = Finding(file: "Agent/Composer.swift", line: 3, text: ".opacity(0.5)")
        #expect(Self.isAllowed(finding, by: Allowed(file: "Agent/Composer.swift", line: nil, reason: "r")))
        #expect(Self.isAllowed(finding, by: Allowed(file: "Agent/Composer.swift", line: "opacity(0.5", reason: "r")))
        #expect(!Self.isAllowed(finding, by: Allowed(file: "Agent/Composer.swift", line: "opacity(0.3", reason: "r")))
        #expect(!Self.isAllowed(finding, by: Allowed(file: "Agent/Composer+Field.swift", line: nil, reason: "r")))
    }
}
