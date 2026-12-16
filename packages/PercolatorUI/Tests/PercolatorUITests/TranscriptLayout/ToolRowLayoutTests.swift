import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers
@testable import PercolatorUI

/// #736: tool rows on the layout core (ADR 0014): a header over a folded body, both laid out once, so expanding a call,
/// its clamped output or a subagent's rows lays nothing out.
@Suite(.timeLimit(.minutes(1))) struct ToolRowLayoutTests {
    static let width = 700.0
    static let context = TranscriptLayoutContext(width: width, bodySize: TranscriptType.designBodySize, linkingFiles: false)
    static let linking = TranscriptLayoutContext(width: width, bodySize: TranscriptType.designBodySize, linkingFiles: true)

    static func layout(_ tool: ToolRow, context: TranscriptLayoutContext = context) -> RowLayout? {
        TranscriptLayoutBuilder.layout(.tool(tool), version: 1, context: context, pieces: TranscriptPieceCache(),
                                       markdown: MarkdownBlockCache(countLimit: 50))
    }

    static func tool(_ name: String = "Bash", id: String = "u", input: JSONValue = .object(["command": .string("ls")]),
                     result: ToolResult? = nil, children: [TranscriptRow] = [], activity: ToolActivity? = nil) -> ToolRow {
        ToolRow(id: id, name: name, input: input, result: result, children: children, activity: activity)
    }

    static func result(_ content: String, id: String = "u", error: Bool = false, truncated: Bool = false,
                       images: [ToolResultImage]? = nil) -> ToolResult {
        ToolResult(toolUseID: id, content: content, isError: error, truncated: truncated, images: images)
    }

    static func texts(_ row: RowLayout) -> [String] {
        row.pieces.flatMap { $0.layout.texts.map(\.layout.string.string) }
    }

    static func fold(_ row: RowLayout, _ key: String) throws -> Fold { try #require(row.folds.first { $0.key == key }) }

    static func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    // MARK: Header

    /// Collapsed, a call is its one header line: the tile, title and trailing on one line, the
    /// chevron at the trailing edge; the whole line toggles its body (key = the call's id, as `ToolLine`).
    @Test func aCollapsedCallIsItsHeaderLine() throws {
        let row = try #require(Self.layout(Self.tool(result: Self.result("a\nb\nc"))))
        let fold = try Self.fold(row, "u")
        #expect(!fold.expandsByDefault)
        let collapsed = row.height(["u": false])
        #expect(abs(collapsed - fold.toggle.height) < 0.001)
        #expect(fold.toggle == CGRect(x: 0, y: 0, width: Self.width, height: fold.toggle.height))
        #expect(fold.toggle.height >= LineGeometry(context: Self.context).slot)
        let chevron = try #require(fold.chevron)
        #expect(abs(chevron.maxX - Self.width) < 0.5 && chevron.midY == fold.toggle.midY)
        #expect(Self.texts(row).prefix(2) == ["ls", "3 lines"])
        #expect(row.regions.first == AccessibleRegion(id: "tool-line-u", rect: fold.toggle, text: "ls, 3 lines", kind: .toggle,
                                                      key: "u"))
        #expect(row.expansionKeys.map(\.key) == ["u"])
    }

    /// A title with a verb draws it medium and primary, its arguments secondary, on one line truncated in the middle.
    @Test func aLongTitleIsOneLineTruncatedInTheMiddle() throws {
        let path = "/" + String(repeating: "deep/", count: 80) + "file.swift"
        let row = try #require(Self.layout(Self.tool("Read", input: .object(["file_path": .string(path)]),
                                                     result: Self.result("x"))))
        let title = try #require(row.pieces.first?.layout.texts.first?.layout)
        #expect(title.lines.count == 1)
        let first = try #require(title.lines.first)
        #expect(first.runs.first?.role == .primary && first.runs.last?.role == .secondary)
        #expect(title.string.string.hasSuffix("file.swift"))
        let chevron = try #require(row.folds.first?.chevron)
        #expect(first.origin.x + first.width < chevron.minX)
    }

    /// A command and a Read line draw one title style (#1119): the lead (program or verb) primary and heavier, the rest
    /// secondary and regular.
    @Test(arguments: [
        (tool(input: .object(["command": .string("git status --short")])), "git", " status --short"),
        (tool("Read", input: .object(["file_path": .string("/src/App.swift")])), "Read", " App.swift"),
    ] as [(ToolRow, String, String)])
    func commandAndReadTitlesShareOneStyle(_ tool: ToolRow, _ lead: String, _ rest: String) throws {
        let row = try #require(Self.layout(tool))
        let title = try #require(row.pieces.first?.layout.texts.first?.layout)
        let runs = try #require(title.lines.first?.runs)
        let string = title.string.string as NSString
        #expect(runs.map { string.substring(with: $0.range) } == [lead, rest])
        try #require(runs.map(\.role) == [.primary, .secondary])
        let weights = runs.map { Self.weight(title.string, at: $0.range.location) }
        #expect(weights[0] > weights[1] + 0.1, "lead \(weights[0]), rest \(weights[1])")
    }

    private static func weight(_ string: NSAttributedString, at index: Int) -> Double {
        guard let font = string.attribute(.font, at: index, effectiveRange: nil) else { return .nan }
        // swiftlint:disable:next force_cast
        let traits = CTFontCopyTraits(font as! CTFont) as NSDictionary
        return (traits[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? .nan
    }

    /// Running: the activity's words then a spinner slot before the chevron; failed: "failed" in the error role behind a
    /// warning glyph.
    @Test func runningAndFailedTrailing() throws {
        let running = try #require(Self.layout(Self.tool(activity: ToolActivity(toolUseID: "u", elapsedSeconds: 45))))
        let header = try #require(running.pieces.first)
        let spinner = try #require(header.layout.decorations.compactMap { if case .spinner(let r) = $0 { r } else { nil } }.first)
        let words = try #require(header.layout.texts.first { $0.layout.string.string == "Running… 45s" })
        #expect(words.origin.x + (words.layout.lines.first?.width ?? 0) <= spinner.minX)
        #expect(Double(spinner.width) == ToolLayout.spinnerSize)

        let failed = try #require(Self.layout(Self.tool(result: Self.result("boom", error: true))))
        let piece = try #require(failed.pieces.first)
        let label = try #require(piece.layout.texts.first { $0.layout.string.string == "failed" })
        #expect(label.layout.lines.first?.runs.first?.role == .error)
        #expect(piece.layout.decorations.contains { if case .symbol(let slot) = $0 { slot.tint == .error } else { false } })
    }

    // MARK: Body

    /// A call's body (its output, a content block `RawJSONTileMetrics.padding` round it) sits `Spacing.s` under its
    /// header; the fold removes header bottom to block bottom, so expanded height minus collapsed height = the body and
    /// its spacing.
    @Test func expandingTheHeaderAddsTheBody() throws {
        let row = try #require(Self.layout(Self.tool(result: Self.result("one\ntwo"))))
        let fold = try Self.fold(row, "u")
        let body = try #require(row.pieces.dropFirst().first)
        let padding = Double(RawJSONTileMetrics.padding)
        #expect(Double(body.origin.y) == fold.start + Double(Spacing.s) + padding)
        #expect(fold.end == Double(body.origin.y) + body.layout.height + padding)
        #expect(row.height(["u": true]) - row.height(["u": false]) == fold.height)
        #expect(row.height(["u": true]) == row.height)
    }

    /// Output past `ToolBodyMetrics.maxContentHeight` is clamped: its own fold (`<id>#output`, collapsed by default) cuts
    /// it there, Show more / Show less under it; expanding it adds the rest.
    @Test func longOutputIsClampedWithShowMore() throws {
        let content = (1 ... 80).map { "line \($0)" }.joined(separator: "\n")
        let row = try #require(Self.layout(Self.tool(result: Self.result(content))))
        let output = try Self.fold(row, "u#output")
        let text = try #require(row.pieces.first { $0.layout.texts.first?.layout.string.string == content })
        #expect(!output.expandsByDefault && output.chevron == nil)
        #expect(output.start == text.origin.y + ToolBodyMetrics.maxContentHeight)
        #expect(output.end == text.origin.y + text.layout.height)
        let labels = row.pieces.filter { $0.shownWhen?.key == "u#output" }
        #expect(labels.map { $0.layout.texts.first?.layout.string.string } == ["Show more", "Show less"])
        #expect(labels.map { $0.shownWhen?.expanded } == [false, true])
        #expect(labels.allSatisfy { $0.origin.y == output.end + Double(Spacing.s) })
        #expect(output.toggle.minY == labels[0].origin.y)
        let clamped = row.height(["u": true, "u#output": false]), whole = row.height(["u": true, "u#output": true])
        #expect(whole - clamped == text.layout.height - ToolBodyMetrics.maxContentHeight)
        // Collapsed, the clamp doesn't matter: the header's fold hides all of it.
        #expect(row.height(["u": false, "u#output": true]) == row.height(["u": false, "u#output": false]))
        #expect(row.regions.contains { $0.id == "tool-output-u" && $0.kind == .toggle && $0.key == "u#output" })
    }

    /// Short output has no clamp fold.
    @Test func shortOutputHasNoClamp() throws {
        let row = try #require(Self.layout(Self.tool(result: Self.result("ok"))))
        #expect(row.folds.map(\.key) == ["u"])
        #expect(!row.pieces.contains { $0.shownWhen != nil })
    }

    /// A truncated result says so under its output.
    @Test func truncatedOutputSaysSo() throws {
        let row = try #require(Self.layout(Self.tool(result: Self.result("partial", truncated: true))))
        let note = try #require(row.pieces.last)
        #expect(note.layout.texts.first?.layout.string.string == "Output truncated")
        #expect(try Self.fold(row, "u").end == note.origin.y + note.layout.height)
    }

    /// A result cut in the middle (head + tail, `omittedBytes`) shows its own marker inline: no note under it, which
    /// would read as if the end were cut.
    @Test func aMiddleCutHasNoNote() throws {
        var result = Self.result("head\n… [9 bytes omitted] …\ntail", truncated: true)
        result.omittedBytes = 9
        let row = try #require(Self.layout(Self.tool(result: result)))
        #expect(!Self.texts(row).contains("Output truncated"))
    }

    /// An edit, however small, opens collapsed: no preview, nothing under the header. Its diff (laid out for the open
    /// state) is one row per line: gutter mark centred in its column, wrapped text after it, a wash under added/removed
    /// lines, a rounded border as the row's backdrop.
    @Test func anEditOpensCollapsedOverItsDiff() throws {
        let edit = Self.tool("Edit", input: .object(["file_path": .string("/a.swift"), "old_string": .string("let a = 1"),
                                                     "new_string": .string("let a = 2\nlet b = 3")]),
                             result: Self.result("ok"))
        let row = try #require(Self.layout(edit))
        #expect(try !Self.fold(row, "u").expandsByDefault)
        #expect(row.expansionKeys.first?.default == false)
        #expect(row.folds.filter { $0.key == "u" }.count == 1, "no preview band")
        let header = try #require(row.pieces.first)
        #expect(row.height([:]) == header.origin.y * 2 + header.layout.height, "closed = the header alone")
        let lines = try #require(EditDiff.lines(for: edit))
        let diff = try #require(row.pieces.first { $0.origin.x == 0 && $0.layout.texts.count == 2 * lines.count })
        #expect(diff.layout.texts.count == 2 * lines.count)
        let gutters = stride(from: 0, to: diff.layout.texts.count, by: 2).map { diff.layout.texts[$0] }
        #expect(gutters.map(\.layout.string.string) == lines.map { InlineDiffView.gutter($0.kind) })
        let textX = Double(Spacing.m) + ToolLayout.gutterWidth + Double(Spacing.s)
        #expect(stride(from: 1, to: diff.layout.texts.count, by: 2).allSatisfy { diff.layout.texts[$0].origin.x == textX })
        let tops = gutters.map(\.origin.y)
        #expect(tops == tops.sorted() && Set(tops).count == tops.count, "one row per line, top-down")
        let washes = diff.layout.decorations.compactMap { if case .fill(_, _, let style) = $0 { style } else { nil } }
        #expect(washes == lines.compactMap { $0.kind == .added ? .diffAdded : $0.kind == .removed ? .diffRemoved : nil })
        let strip = try #require(row.pieces.first { $0.origin.y + $0.layout.height == diff.origin.y && $0.origin.x == 0 })
        #expect(row.backdrops.filter { $0.rect.minX == 0 } == ContentBlockFrame(context: Self.context).backdrops(
            CGRect(x: 0, y: strip.origin.y, width: Self.width, height: strip.layout.height + diff.layout.height),
            clipsPieces: true), "one content block round header and lines")
    }

    /// A finished edit's header ends in "+N" in `.added` (green) then "−M" in `.removed` (red), and still says "+N −M".
    @Test func anEditsLineCountsDrawGreenAndRed() throws {
        let edit = Self.tool("Edit", input: .object(["file_path": .string("/a.swift"), "old_string": .string("a\nb"),
                                                     "new_string": .string("c")]),
                             result: Self.result("ok"))
        let row = try #require(Self.layout(edit))
        let header = try #require(row.pieces.first)
        let counts = header.layout.texts.filter { text in text.layout.lines.flatMap(\.runs).contains { $0.role == .added || $0.role == .removed } }
            .sorted { $0.origin.x < $1.origin.x }
        #expect(counts.map(\.layout.string.string) == ["+1", "−2"])
        #expect(counts.map { $0.layout.lines.flatMap(\.runs).map(\.role) } == [[.added], [.removed]])
        #expect(row.regions.first { $0.id == "tool-line-u" }?.text.hasSuffix("+1 −2") == true)
    }

    /// A diff line wraps under its own text column, never back under the gutter.
    @Test func aLongDiffLineWrapsInItsColumn() throws {
        let long = String(repeating: "word ", count: 60)
        let row = try #require(Self.layout(Self.tool("Write", input: .object(["file_path": .string("/a.txt"),
                                                                              "content": .string(long)]))))
        let diff = try #require(row.pieces.dropFirst(2).first)
        let text = try #require(diff.layout.texts.last)
        #expect(text.layout.lines.count > 1)
        #expect(text.layout.lines.allSatisfy { $0.origin.x == 0 })
        #expect(diff.layout.height == text.layout.height)
    }

    /// Code in a known language is highlighted: its runs carry syntax roles (coloured at draw time).
    @Test func aDiffIsHighlightedForItsLanguage() throws {
        let row = try #require(Self.layout(Self.tool("Write", input: .object(["file_path": .string("/a.swift"),
                                                                              "content": .string("let a = \"x\"")]))))
        let diff = try #require(row.pieces.dropFirst(2).first)
        let roles = Set(diff.layout.texts.flatMap { $0.layout.lines.flatMap { $0.runs.map(\.role) } })
        #expect(roles.contains(.keyword) && roles.contains(.string))
        let plain = try #require(Self.layout(Self.tool("Write", input: .object(["file_path": .string("/a.unknownext"),
                                                                                "content": .string("let a = \"x\"")]))))
        let plainRoles = Set(plain.pieces.dropFirst(2).first?.layout.texts.flatMap { $0.layout.lines.flatMap { $0.runs.map(\.role) } } ?? [])
        #expect(plainRoles.isSubset(of: [.primary, .secondary]))
    }

    /// A call without a result shows its raw input in a tile clamped at `RawJSONTileMetrics.maxBodyHeight`; the tile is a
    /// backdrop that shortens with the clamp.
    @Test func rawInputIsATileClampedAtItsCap() throws {
        let object = JSONValue.object(Dictionary(uniqueKeysWithValues: (1 ... 40).map { ("key\($0)", JSONValue.string("v")) }))
        let row = try #require(Self.layout(Self.tool("Mystery", input: object)))
        let output = try Self.fold(row, "u#output")
        let tile = try #require(row.backdrops.first)
        #expect(Array(row.backdrops.prefix(2)) == ContentBlockFrame(context: Self.context).backdrops(tile.rect))
        let text = try #require(row.pieces.first { $0.layout.texts.first?.layout.string.string == object.prettyPrinted })
        #expect(Double(text.origin.x) == Double(RawJSONTileMetrics.padding))
        // Primary, as `RawJSONTile` (#813: secondary misses 4.5:1 on the light tile).
        #expect(Set(text.layout.texts.flatMap { $0.layout.lines.flatMap { $0.runs.map(\.role) } }) == [.primary])
        #expect(output.start == text.origin.y + RawJSONTileMetrics.maxBodyHeight)
        let clamped = FoldGeometry(folds: row.folds, expansion: ["u": true, "u#output": false])
        #expect(abs(Double(clamped.rect(tile.rect).height) - (Double(tile.rect.height) - output.height)) < 0.001)
        #expect(abs(Double(tile.rect.maxY) - Double(output.toggle.maxY) - Double(RawJSONTileMetrics.padding)) < 0.001)
    }

    /// A call with no diff, result or input has nothing to expand (#857): just its header, no fold (see
    /// `TranscriptPolishTests`).
    @Test func anEmptyBodyIsJustTheHeader() throws {
        let row = try #require(Self.layout(Self.tool("Mystery", input: .null)))
        #expect(row.folds.isEmpty)
        #expect(row.height(["u": true]) == row.height(["u": false]))
    }

    // MARK: Pictures

    /// A result's pictures are fitted in the row's width and `maxContentHeight` (sized from their headers), stacked over
    /// the output; with file linking each is an `Open Picture` button `tool-picture-<tool>-<n>`; undecodable ones skip.
    @Test func picturesAreFittedSlotsOverTheOutput() throws {
        let wide = ToolResultImage(mimeType: "image/png", data: try Self.png(width: 640, height: 320), width: 640, height: 320)
        let tall = ToolResultImage(mimeType: "image/png", data: try Self.png(width: 100, height: 400), width: 100, height: 400)
        let broken = ToolResultImage(mimeType: "image/png", data: Data([1, 2, 3]), width: 10, height: 10)
        let tool = Self.tool("Read", input: .object(["file_path": .string("/s.png")]),
                             result: Self.result("pic", images: [wide, broken, tall]))
        let row = try #require(Self.layout(tool, context: Self.linking))
        let slots = row.pieces.flatMap { $0.layout.decorations.compactMap { if case .picture(let s) = $0 { s } else { nil } } }
        #expect(slots.map { $0.rect.size } == [CGSize(width: 480, height: 240), CGSize(width: 60, height: 240)])
        #expect(slots.map { $0.slot } == ["u|0", "u|2"])
        #expect(slots.map { $0.id } == ["tool-picture-u-0", "tool-picture-u-1"])
        #expect(slots.allSatisfy { $0.source == .picture($0.picture.data, path: "/s.png") })
        let buttons = row.regions.filter { if case .picture = $0.kind { true } else { false } }
        #expect(buttons.map { $0.id } == ["tool-picture-u-0", "tool-picture-u-1"])
        #expect(buttons.allSatisfy { $0.text == "Open Picture" })
        let pieces = row.pieces.filter { $0.layout.decorations.contains { if case .picture = $0 { true } else { false } } }
        let output = try #require(row.pieces.first { $0.layout.texts.first?.layout.string.string == "pic" })
        #expect(Double(pieces[1].origin.y) == Double(pieces[0].origin.y) + 240 + Double(Spacing.s))
        #expect(Double(output.origin.y) == Double(pieces[1].origin.y) + 240 + Double(Spacing.s)
            + Double(RawJSONTileMetrics.padding), "in its content block")

        let unlinked = try #require(Self.layout(tool))
        #expect(!unlinked.regions.contains { if case .picture = $0.kind { true } else { false } })
        #expect(unlinked.regions.contains { $0.text == "Screenshot" })
    }

    // MARK: Subagents

    static func subagent(_ children: [TranscriptRow], result: ToolResult? = nil) -> ToolRow {
        Self.tool("Task", id: "s", input: .object(["description": .string("review")]), result: result, children: children)
    }

    /// A subagent starts collapsed (`<id>#subagent`); expanded, its rows sit `Spacing.xl` in,
    /// `TranscriptGap.work` apart (the first `Spacing.m` under Open in Tasks), inset by the card padding (#1441); each nested call keeps its own fold.
    @Test func aSubagentNestsItsRowsWithTheirFolds() throws {
        let inner = Self.tool(id: "c", result: Self.result("x", id: "c"))
        let reply = TranscriptRow.text(id: "r", text: "Found it.", isStreaming: false)
        let row = try #require(Self.layout(Self.subagent([.tool(inner), reply], result: Self.result("done", id: "s"))))
        let fold = try Self.fold(row, "s#subagent")
        #expect(!fold.expandsByDefault)
        #expect(abs(row.height(["s#subagent": false]) - fold.toggle.height) < 0.001)
        #expect(row.regions.first?.id == "tool-line-s" && row.regions.first?.key == "s#subagent")
        let nested = try Self.fold(row, "c")
        #expect(nested.start > fold.start && nested.end <= fold.end)
        // #1441: nested rows are inset by the card padding on both sides.
        let padding = Double(TranscriptStyle.current.card.padding)
        #expect(nested.toggle.minX == padding && nested.toggle.width == Self.width - 2 * padding)
        #expect(row.regions.contains { $0.id == "tool-line-c" && $0.key == "c" })
        let open = try #require(row.pieces.first { piece in
            piece.layout.decorations.contains { if case .openInTasks(_, "s") = $0 { true } else { false } }
        })
        #expect(Double(open.origin.y) == fold.start + padding)
        #expect(abs(Double(nested.toggle.minY) - (Double(open.origin.y) + open.layout.height + Double(Spacing.m))) < 0.001)
        // The card's frame holds it all; the band is its header (the fold starts under it).
        let frame = try #require(row.backdrops.first { if case .border = $0.kind { true } else { false } })
        #expect(frame.rect == CGRect(x: 0, y: 0, width: Self.width, height: fold.end) && fold.end == row.height)
        let band = try #require(row.backdrops.first { $0.clip == frame.rect })
        #expect(Double(band.rect.maxY) == fold.start)
        // The inner call expanding grows the block by its body only, and only while the block is open.
        let open1 = row.height(["s#subagent": true, "c": false]), open2 = row.height(["s#subagent": true, "c": true])
        #expect(open2 - open1 == nested.height)
        #expect(row.height(["s#subagent": false, "c": true]) == row.height(["s#subagent": false, "c": false]))
        #expect(row.regions.contains { $0.text == "Found it." }, "a nested reply reads as its text")
    }

    /// A nested thought becomes a fold of its own (key = its id) with its chevron; its label is a toggle element.
    /// A nested row whose toggle can't become a fold (a clamped queued prompt keeps its bubble) is placed in its settled
    /// collapsed state: no state-only pieces, no toggle without a fold, its collapsed height.
    @Test func aNestedRowThatCantFoldIsPlacedCollapsed() throws {
        let long = (0 ..< 40).map { "line \($0)" }.joined(separator: "\n")
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: long, queuedAt: Date(timeIntervalSince1970: 0)), paused: false)
        var nested = Self.context
        nested.width -= Double(Spacing.xl)
        nested.nested = true
        let standalone = TranscriptLayoutBuilder.layout(queued, version: 1, context: nested, pieces: TranscriptPieceCache())
        let collapsed = try #require(standalone.collapsedHeight)
        try #require(standalone.foldable() == nil)
        let row = try #require(Self.layout(Self.subagent([queued])))
        #expect(!row.pieces.contains { $0.collapsedOnly || $0.expandedOnly })
        let foldKeys = Set(row.folds.map(\.key))
        #expect(row.regions.allSatisfy { $0.kind != .toggle || foldKeys.contains($0.key ?? "") })
        let open = row.height(["s#subagent": true]), shut = row.height(["s#subagent": false])
        #expect(open - shut > collapsed - 0.5)
        #expect(open - shut < standalone.height)
    }

    @Test func aNestedThoughtFoldsUnderItsLabel() throws {
        let thought = TranscriptRow.thinking(id: "t", text: "Hmm.\n\nYes.", isStreaming: false)
        let row = try #require(Self.layout(Self.subagent([thought])))
        let fold = try Self.fold(row, "t")
        #expect(!fold.expandsByDefault && fold.chevron != nil)
        #expect(!row.pieces.contains { $0.expandedOnly || $0.layout.decorations.contains { if case .chevron = $0 { true } else { false } } })
        #expect(row.regions.contains { $0.kind == .toggle && $0.key == "t" && $0.text == "Thought" })
        let standalone = TranscriptLayoutBuilder.layout(thought, version: 1, context: Self.context,
                                                                     pieces: TranscriptPieceCache())
        #expect(fold.height == standalone.height - (standalone.collapsedHeight ?? 0))
    }

    /// A running subagent shows its spinner; a failed one its warning.
    @Test func aSubagentsTrailingFollowsItsState() throws {
        var busy = Self.subagent([])
        busy = ToolRow(id: busy.id, name: busy.name, input: busy.input, result: nil, children: [],
                       activity: ToolActivity(toolUseID: "s", checkingPermission: true))
        let running = try #require(Self.layout(busy))
        #expect(running.pieces[0].layout.decorations.contains { if case .spinner = $0 { true } else { false } })
        #expect(Self.texts(running).contains("Checking permission…"))
        #expect(running.regions.first?.text.hasSuffix("Checking permission…") == true)
        let failed = try #require(Self.layout(Self.subagent([], result: Self.result("x", id: "s", error: true))))
        #expect(failed.pieces[0].layout.decorations.contains { if case .symbol(let s) = $0 { s.tint == .error } else { false } })
        #expect(failed.regions.first?.text.hasSuffix("failed") == true)
    }

    // MARK: Fold geometry

    /// Collapsed bands move what follows up; a band inside a collapsed one counts once (the outer); a piece a band cuts
    /// shows to the cut; one inside a band is hidden.
    @Test func foldGeometryMapsAllOpenPositions() {
        let outer = Fold(key: "o", expandsByDefault: true, start: 10, end: 110, toggle: .zero)
        let inner = Fold(key: "i", expandsByDefault: true, start: 50, end: 90, toggle: .zero)
        let later = Fold(key: "l", expandsByDefault: false, start: 200, end: 220, toggle: .zero)
        let open = FoldGeometry(folds: [outer, inner, later], expansion: ["l": true])
        #expect(open.removed == 0 && open.y(150) == 150)
        let innerShut = FoldGeometry(folds: [outer, inner, later], expansion: ["i": false, "l": true])
        #expect(innerShut.removed == 40 && innerShut.y(100) == 60 && innerShut.y(70) == 50)
        #expect(innerShut.hides(top: 60, bottom: 80) && !innerShut.hides(top: 40, bottom: 60))
        #expect(innerShut.clipHeight(top: 40, bottom: 60) == 10)
        let bothShut = FoldGeometry(folds: [outer, inner, later], expansion: ["o": false, "i": false])
        #expect(bothShut.bands.map(\.key) == ["o", "l"], "the inner band counts inside the outer one")
        #expect(bothShut.removed == 120 && bothShut.y(300) == 180)
        #expect(bothShut.rect(CGRect(x: 0, y: 0, width: 5, height: 300)).height == 180)
    }

    /// A clamp key belongs to its call's row (expansion re-measures and prunes with it).
    @Test @MainActor func anOutputKeyBelongsToItsCall() {
        #expect(TranscriptRowState.owner(ofKey: "u" + ToolLayout.outputSuffix) == "u")
        let state = TranscriptRowState()
        state.setExpanded("u#output", true)
        state.prune(keeping: ["u"])
        #expect(state.isExpanded("u#output", default: false))
    }
}

/// #1338: no vertical insets; a subagent's rows are `TranscriptGap.work` apart.
extension ToolRowLayoutTests {
    @Test func aToolLineStartsAtZeroAndEndsAtItsContent() throws {
        let row = try #require(Self.layout(Self.tool(result: Self.result("a\nb\nc"))))
        let fold = try Self.fold(row, "u")
        #expect(row.pieces.first?.origin.y == 0 && fold.toggle.minY == 0)
        #expect(row.height == fold.end, "open: the body's bottom")
        #expect(abs(row.height(["u": false]) - fold.toggle.height) < 0.001)
    }

    @Test func aSubagentsRowsAreOneWorkGapApart() throws {
        let first = Self.tool(id: "c1", result: Self.result("x", id: "c1"))
        let second = Self.tool(id: "c2", result: Self.result("y", id: "c2"))
        let row = try #require(Self.layout(Self.subagent([.tool(first), .tool(second)])))
        let fold = try Self.fold(row, "s#subagent")
        let a = try Self.fold(row, "c1"), b = try Self.fold(row, "c2")
        #expect(abs(b.toggle.minY - a.end - TranscriptGap.work) < 0.001)
        // #1441: the header sits in the card's band, the padding in; the toggle is the whole band.
        #expect(row.pieces.first?.origin.y == TranscriptStyle.current.card.padding && fold.toggle.minY == 0)
        #expect(row.height == fold.end)
    }
}
