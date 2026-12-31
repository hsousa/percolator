import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PercolatorProtocol

/// A tool result's picture in its row (#318): fitted in `rect` (leading, up to `ToolBodyMetrics.maxContentHeight`); the
/// cell decodes it through `ToolResultPictures` (keyed by `slot`) and a click opens it in the viewer.
struct PictureSlot: Equatable, Sendable {
    let rect: CGRect
    let picture: ToolResultImage
    /// `ToolResultPictures`' cache slot: `<tool call>|<index in the result>`.
    let slot: String
    /// What the viewer shows (`ToolFile.viewerSource`).
    let source: ImageViewerItem.Source
    /// `tool-picture-<tool>-<n>`.
    let id: String
    /// The turn's other images, for the viewer's previous and next (#1522).
    var siblings: ImageViewerItem.Siblings?
    /// The picture is cut to it: a bordered one's border radius.
    var cornerRadius = 0.0
}

/// A tool call's row (ADR 0014, #736), as `ToolLine` and `SubagentBlock` draw it: a one-line header (symbol tile,
/// verb + arguments, trailing result or running activity, chevron) over its body, which a fold collapses
/// (`ToolSummary.opensExpanded`). Output past its cap (result text `ToolBodyMetrics.maxContentHeight`, raw JSON
/// `RawJSONTileMetrics.maxBodyHeight`) is clamped under a fade with Show more / Show less, its own fold
/// (`<id>#output`). A subagent's rows are laid out nested under its header, each keeping its own folds.
enum ToolLayout {
    /// The key of a tool output's clamp fold beside its call's own.
    static let outputSuffix = "#output"
    /// `ProgressView().controlSize(.small)`.
    static let spinnerSize = 16.0
    /// `InlineDiffView`'s gutter column.
    static let gutterWidth = 12.0

    static func make(_ tool: ToolRow, version: Int, context: TranscriptLayoutContext, pieces: TranscriptPieceCache,
                     markdown: MarkdownBlockCache) -> RowLayout {
        if let record = QuestionRecord.make(for: tool) {
            return CardRowLayout.record(tool, record: record, version: version, context: context)
        }
        if ToolSummary.isSubagent(tool.name) {
            return subagent(tool, version: version, context: context, pieces: pieces, markdown: markdown)
        }
        if showsGeneratedImage(tool) {
            return generatedImage(tool, version: version, context: context)
        }
        return line(tool, version: version, context: context)
    }

    // MARK: Generated image

    /// A generation under way or with a picture (#1310); one that failed or never finished is a plain line.
    static func showsGeneratedImage(_ tool: ToolRow) -> Bool {
        !tool.isInGallery && makesPicture(tool)
    }

    /// Whether the call generates or generated a picture (the turn's gallery shows it, #1522).
    static func makesPicture(_ tool: ToolRow) -> Bool {
        guard tool.kind == .imageGeneration, tool.denial == nil else { return false }
        return tool.isRunning || tool.result?.images?.isEmpty == false
    }

    /// The header over the picture, never folded away; while it generates, a bubbling placeholder in its place. The
    /// prompt folds under the picture, closed.
    private static func generatedImage(_ tool: ToolRow, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let header = Header.tool(ToolSummary(tool), tool: tool, context: context)
        var build = Build(top: 0)
        build.add(header.piece, at: CGPoint(x: 0, y: 0))
        let headerRect = CGRect(x: 0, y: 0, width: context.width, height: header.height)
        var y = headerRect.maxY + Double(Spacing.s)
        var promptStart: Double?
        if let result = tool.result {
            let body = Body(tool: tool, context: context)
            y = body.addPictures(of: result, from: y, into: &build)
            if ToolSummary.isExpandable(tool) {
                promptStart = y
                y = body.output(result, top: y + Double(Spacing.s), into: &build)
            }
        } else {
            let side = min(context.width, ToolBodyMetrics.maxContentHeight)
            let mark = ToolBodyMetrics.placeholderMarkSize
            build.backdrops += ContentBlockFrame(context: context).backdrops(CGRect(x: 0, y: y, width: side, height: side))
            build.add(PieceLayout(texts: [], quoteBar: nil, height: mark,
                                  decorations: [.bubbles(CGRect(x: 0, y: 0, width: mark, height: mark))]),
                      at: CGPoint(x: (side - mark) / 2, y: y + (side - mark) / 2))
            y += side
        }
        if let promptStart {
            build.folds.insert(Fold(key: tool.id, expandsByDefault: false, start: promptStart, end: y, toggle: headerRect,
                                    chevron: header.chevron), at: 0)
            build.regions.insert(AccessibleRegion(id: "tool-line-\(tool.id)", rect: headerRect, text: header.label,
                                                  kind: .toggle, key: tool.id), at: 0)
        } else {
            build.regions.insert(AccessibleRegion(id: "tool-line-\(tool.id)", rect: headerRect, text: header.label), at: 0)
        }
        return build.row(id: tool.id, version: version, context: context, height: y)
    }

    // MARK: Tool group

    /// A run of calls (#580) as `▤ Ran 2 commands, read 3 files` over its entries (`ToolGroupText`), two folds deep. The
    /// group's key is its row id (default collapsed, a toggle over the header); opened, one entry line per call
    /// (`line` with `entry`: verb secondary, subject primary) nests `Spacing.xl` in behind a 1 pt bar, each its own
    /// call's fold to today's body, so a call's state is the same grouped or not. While a call runs, the closed group
    /// also shows the newest running call's line under the header (an inverted band of the same key: the open group
    /// drops it, its entries show the call).
    /// Thoughts (#1291) and subagents are steps too: each laid out as its own row nested (a thought's toggle a fold).
    static func group(_ group: ToolGroup, version: Int, context: TranscriptLayoutContext, pieces: TranscriptPieceCache,
                      markdown: MarkdownBlockCache) -> RowLayout {
        if let live = group.live {
            return liveSlot(group, live: live, version: version, context: context, pieces: pieces, markdown: markdown)
        }
        let key = group.id
        let header = Header.group(group, context: context)
        var build = Build(top: 0)
        build.add(header.piece, at: CGPoint(x: 0, y: 0))
        let headerBottom = header.height
        var bandStart = headerBottom
        if let running = ToolJobRules.liveMember(of: group) {
            let textX = LineGeometry(context: context).textX
            let live = Header.entry(running, context: context, indent: textX)
            let top = headerBottom + Double(Spacing.s)
            build.add(live.piece, at: CGPoint(x: 0, y: top))
            let rect = CGRect(x: 0, y: top, width: context.width, height: live.height)
            build.regions.append(AccessibleRegion(id: "tool-group-live-\(running.id)", rect: rect, text: live.label))
            bandStart = rect.maxY
            // The member's job line (#1100) rides in the band under it.
            if let job = running.job {
                bandStart = addJobLine(job, into: &build, top: bandStart, indent: textX,
                                       context: context, id: "tool-group-live-job-\(running.id)")
            }
            build.folds.append(Fold(key: key, expandsByDefault: false, start: headerBottom, end: bandStart, toggle: rect, inverted: true))
        }
        let stackEnd = addMembers(group, into: &build, top: bandStart + Double(Spacing.s), version: version, context: context,
                                  pieces: pieces, markdown: markdown)
        let fold = Fold(key: key, expandsByDefault: false, start: bandStart, end: stackEnd,
                        toggle: CGRect(x: 0, y: 0, width: context.width, height: header.height),
                        chevron: header.chevron)
        build.folds.insert(fold, at: 0)
        build.regions.insert(AccessibleRegion(id: "tool-group-\(group.members.first?.id ?? "")", rect: fold.toggle, text: header.label,
                                              kind: .toggle, key: key), at: 0)
        return build.row(id: group.id, version: version, context: context, height: stackEnd)
    }

    /// A group's steps from `top`, one entry per call (a thought or subagent as its own row), nested `Spacing.xl` in
    /// behind a 1 pt bar; returns their bottom.
    static func addMembers(_ group: ToolGroup, into build: inout Build, top: Double, version: Int,
                           context: TranscriptLayoutContext, pieces: TranscriptPieceCache,
                           markdown: MarkdownBlockCache) -> Double {
        let indent = Double(Spacing.xl)
        var nested = context
        nested.width = max(context.width - indent, 1)
        nested.nested = true
        var y = top
        for (index, member) in group.members.enumerated() {
            if index > 0 { y += TranscriptGap.work }
            let layout: RowLayout
            switch member {
            case .tool(let tool) where !ToolSummary.isSubagent(tool.name):
                layout = line(tool, version: version, context: nested, entry: true)
            default:
                let row = TranscriptLayoutBuilder.layout(member.row, version: version, context: nested, pieces: pieces,
                                                         markdown: markdown)
                layout = row.foldable() ?? row.settledCollapsed()
            }
            build.embed(layout, at: CGPoint(x: indent, y: y))
            y += layout.height
        }
        build.backdrops.append(.init(rect: CGRect(x: 0, y: top, width: 1, height: y - top), radius: 0, kind: .fill(.quaternary)))
        return y
    }

    // MARK: Tool line

    /// `entry`: a group's entry line (`Header.entry`, no preview band), nested in the group.
    private static func line(_ tool: ToolRow, version: Int, context: TranscriptLayoutContext, entry: Bool = false) -> RowLayout {
        let header = entry ? Header.entry(tool, context: context) : Header.tool(ToolSummary(tool), tool: tool, context: context)
        var build = Build(top: 0)
        build.add(header.piece, at: CGPoint(x: 0, y: 0))
        var headerBottom = header.height
        // The session's slot job (#1100), under the title, outside the fold: shown open or closed.
        if let job = tool.job {
            headerBottom = addJobLine(job, into: &build, top: headerBottom, indent: entry ? 0 : LineGeometry(context: context).textX,
                                      context: context, id: "tool-job-\(tool.id)")
        }
        build.y = headerBottom
        // Nothing to expand (#857): the bare header, no chevron, no toggle.
        guard ToolSummary.isExpandable(tool) else {
            build.regions.append(AccessibleRegion(id: "tool-line-\(tool.id)",
                                                  rect: CGRect(x: 0, y: 0, width: context.width, height: header.height),
                                                  text: header.label))
            return build.row(id: tool.id, version: version, context: context, height: headerBottom)
        }
        let body = Body(tool: tool, context: context)
        body.lay(into: &build, from: headerBottom + Double(Spacing.s))
        let bodyEnd = build.y
        let fold = Fold(key: tool.id, expandsByDefault: ToolSummary.opensExpanded(tool), start: headerBottom, end: bodyEnd,
                        toggle: CGRect(x: 0, y: 0, width: context.width, height: header.height),
                        chevron: header.chevron)
        build.folds.insert(fold, at: 0)
        build.regions.insert(AccessibleRegion(id: "tool-line-\(tool.id)", rect: fold.toggle, text: header.label, kind: .toggle,
                                              key: tool.id), at: 0)
        return build.row(id: tool.id, version: version, context: context, height: bodyEnd)
    }

    // MARK: Job line

    /// `↳ <job line>` (#1100) `ToolJobMetrics.gap` under `top`, `indent` in: metadata, wrapping (never truncated),
    /// secondary while the job runs, the waiting tint while it waits. Returns its bottom.
    static func addJobLine(_ job: ToolJob, into build: inout Build, top: Double, indent: Double,
                           context: TranscriptLayoutContext, id: String) -> Double {
        let size = TranscriptType.size(.metadata, bodySize: context.bodySize)
        let font = TranscriptFonts.monospacedDigits(TranscriptFonts.system(size: size))
        let text = ToolJobRules.text(job)
        let layout = TextLayout(TranscriptText.plain(text, font: font, role: job.isWaiting ? .waiting : .secondary), x: 0,
                                width: max(context.width - indent, 1), lineSpacing: 0)
        let y = top + ToolJobMetrics.gap
        build.add(PieceLayout(texts: [.init(layout: layout, origin: .zero, role: .body)], quoteBar: nil, height: layout.height),
                  at: CGPoint(x: indent, y: y))
        build.regions.append(AccessibleRegion(id: id, rect: CGRect(x: indent, y: y, width: max(context.width - indent, 1),
                                                                   height: layout.height), text: text))
        return y + layout.height
    }

    // MARK: Subagent

    /// A card (`CardFrame`, #1441) the column wide: `◇ Subagent name · 3 tools · done` in its band (`SubagentBlock`),
    /// folding Open in Tasks (at the header's text) and each nested row `TranscriptGap.work` apart, inset by the card
    /// padding.
    private static func subagent(_ tool: ToolRow, version: Int, context: TranscriptLayoutContext, pieces: TranscriptPieceCache,
                                 markdown: MarkdownBlockCache) -> RowLayout {
        let key = tool.id + TranscriptRowState.subagentSuffix
        let frame = CardFrame(context: context)
        let padding = frame.padding
        let width = context.width
        var nested = context
        nested.width = max(width - 2 * padding, 1)
        nested.nested = true
        // A nested row's own toggle becomes a fold; one that can't (a clamped queued prompt) is placed collapsed.
        let children = tool.children.map { child in
            let layout = TranscriptLayoutBuilder.layout(child, version: version, context: nested, pieces: pieces, markdown: markdown)
            return (child, layout.foldable() ?? layout.settledCollapsed())
        }
        let header = Header.subagent(tool, context: nested)
        var build = Build(top: 0)
        build.add(header.piece, at: CGPoint(x: padding, y: padding))
        let band = frame.bandHeight(header: header.height)
        var y = band + padding
        // Open in Tasks (caption, borderless): reserved whether or not the surface offers it for this call.
        let caption = TranscriptFonts.system(size: TranscriptType.size(.caption, bodySize: context.bodySize))
        let open = TextLayout(TranscriptText.plain(String(localized: "Open in Tasks", bundle: .module), font: caption,
                                                   role: .link),
                              x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0)
        let openRect = CGRect(x: frame.textX, y: y, width: open.lines.first?.width ?? 0, height: open.height)
        build.add(PieceLayout(texts: [], quoteBar: nil, height: open.height,
                              decorations: [.openInTasks(CGRect(origin: .zero, size: openRect.size), toolID: tool.id)]),
                  at: openRect.origin)
        y += open.height
        for (index, (_, layout)) in children.enumerated() {
            y += index == 0 ? Double(Spacing.m) : TranscriptGap.work
            build.embed(layout, at: CGPoint(x: padding, y: y))
            y += layout.height
        }
        let cardBottom = y + padding
        // The card's backdrops first: drawn under the nested rows' own.
        build.backdrops.insert(contentsOf: frame.backdrops(box: CGRect(x: 0, y: 0, width: width, height: cardBottom), band: band),
                               at: 0)
        let fold = Fold(key: key, expandsByDefault: false, start: band, end: cardBottom,
                        toggle: CGRect(x: 0, y: 0, width: width, height: band),
                        chevron: header.chevron.offsetBy(dx: padding, dy: padding))
        build.folds.insert(fold, at: 0)
        build.regions.insert(AccessibleRegion(id: "tool-line-\(tool.id)", rect: fold.toggle, text: header.label, kind: .toggle,
                                              key: key), at: 0)
        return build.row(id: tool.id, version: version, context: context, height: cardBottom)
    }

    // MARK: Building

    /// A row being stacked: pieces, folds, regions, backdrops at all-open positions.
    struct Build {
        var y: Double
        var pieces: [RowLayout.PlacedPiece] = []
        var folds: [Fold] = []
        var regions: [AccessibleRegion] = []
        var backdrops: [RowLayout.Backdrop] = []
        var pieceKeys: [TranscriptPieceCache.Key] = []
        var streams: [String] = []

        init(top: Double) { y = top }

        mutating func add(_ piece: PieceLayout, at origin: CGPoint, opacity: Double = 1, shownWhen: FoldCondition? = nil) {
            var placed = RowLayout.PlacedPiece(layout: piece, origin: origin, quoteBarAbove: 0)
            placed.shownWhen = shownWhen
            placed.opacity = opacity
            pieces.append(placed)
        }

        /// A nested row's layout (made `foldable`) placed with its origin at `origin`; its regions (a row without any:
        /// its text as one) come along.
        mutating func embed(_ layout: RowLayout, at origin: CGPoint) {
            pieces += layout.pieces.map { $0.offsetBy(origin) }
            folds += layout.folds.map { $0.offsetBy(origin) }
            backdrops += layout.backdrops.map { $0.offsetBy(dx: origin.x, dy: origin.y) }
            pieceKeys += layout.pieceKeys
            streams += layout.streams
            let own = layout.regions.isEmpty ? layout.textRegions() : layout.regions
            regions += own.map { region in
                var moved = AccessibleRegion(id: region.id, rect: region.rect.offsetBy(dx: origin.x, dy: origin.y),
                                             text: region.text, kind: region.kind, collapsedText: region.collapsedText,
                                             key: region.kind == .toggle ? region.key ?? layout.expansionID : region.key,
                                             onOff: region.onOff)
                moved.collapsedRect = region.collapsedRect?.offsetBy(dx: origin.x, dy: origin.y)
                return moved
            }
        }

        func row(id: String, version: Int, context: TranscriptLayoutContext, height: Double) -> RowLayout {
            var row = RowLayout(id: id, version: version, context: context, pieces: pieces, height: height,
                                pieceKeys: pieceKeys, regions: regions)
            row.folds = folds
            row.backdrops = backdrops
            row.streams = streams
            return row
        }
    }

    // MARK: Header

    /// A header line: its piece (relative to the line's top), height, chevron and what it reads as.
    struct Header {
        let piece: PieceLayout
        let height: Double
        let chevron: CGRect
        let label: String

        /// `ToolLine`'s: a line (`LineGeometry`): mark, title (verb medium primary, arguments secondary, truncated in the middle), trailing
        /// (result, failed, or the running activity and a spinner), chevron; `Spacing.m` apart.
        static func tool(_ summary: ToolSummary, tool: ToolRow, context: TranscriptLayoutContext) -> Header {
            let body = context.bodySize
            let gap = Double(Spacing.m)
            let line = LineGeometry(context: context)
            var spoken = summary.title
            let trailing = Self.trailing(summary, tool: tool, context: context, spoken: &spoken)
            let titleX = line.textX
            let titleWidth = max(trailing.left - gap - titleX, 1)
            let title = TextLayout(titleString(summary, size: body), x: 0, width: titleWidth, lineSpacing: 0, maxLines: 1,
                                   truncation: .middle)
            let height = max(line.slot, title.height, trailing.height)
            var decorations: [PieceLayout.Decoration] = [line.mark(summary.symbol, midY: height / 2)]
            var texts: [PieceLayout.PlacedText] = [.init(layout: title, origin: CGPoint(x: titleX, y: (height - title.height) / 2),
                                                         role: .body)]
            trailing.place(height: height, texts: &texts, decorations: &decorations)
            return Header(piece: PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: decorations),
                          height: height, chevron: trailing.chevron(height: height), label: spoken)
        }

        /// A call's trailing items: running = spinner and activity words, failed = the result's words (or "failed") and a
        /// triangle, else the result's words; `spoken` gains what they say.
        private static func trailing(_ summary: ToolSummary, tool: ToolRow, context: TranscriptLayoutContext,
                                     spoken: inout String) -> Trailing {
            let meta = TranscriptType.size(.metadata, bodySize: context.bodySize)
            var trailing = Trailing(context: context, chevronSize: TranscriptType.size(.caption2, bodySize: context.bodySize))
            switch summary.status {
            case .running:
                trailing.spinner()
                // A waiting slot job (#1100) tints the call's status in its time's place.
                if let status = ToolJobRules.status(of: tool) {
                    trailing.text(status, size: meta, role: .waiting, spacing: Double(Spacing.s))
                    spoken += ", " + status
                } else if let label = ToolActivityText.label(tool.activity) {
                    trailing.text(label, size: meta, role: .secondary, spacing: Double(Spacing.s))
                    spoken += ", " + label
                }
            case .failure:
                let text = summary.trailing ?? String(localized: "failed", bundle: .module)
                trailing.text(text, size: meta, role: .error, spacing: 0)
                trailing.symbol("exclamationmark.triangle.fill", size: meta, tint: .error, spacing: Double(Spacing.xs))
                spoken += ", " + text
            case .success:
                if let changes = summary.changes {
                    // `ToolLine`'s: "+N" green, "−M" red, `Spacing.xs` apart (right to left).
                    trailing.text(changes.removedText, size: meta, role: .removed, spacing: 0)
                    trailing.text(changes.addedText, size: meta, role: .added, spacing: Double(Spacing.xs))
                    spoken += ", " + (summary.trailing ?? "")
                } else if let text = summary.trailing {
                    trailing.text(text, size: meta, role: .secondary, spacing: 0)
                    spoken += ", " + text
                }
            }
            if let mark = tool.decision {
                // The answer to the call's approval (#941), left of the result's words.
                let gap = trailing.items.isEmpty ? 0 : Double(Spacing.s)
                trailing.text(mark.label, size: meta, role: mark == .denied ? .error : .secondary, spacing: gap)
                spoken += ", " + mark.label
            }
            return trailing
        }

        /// A group's header: tile, its words (`ToolGroupText.title`, then `ToolGroupText.latest` secondary; one line cut at
        /// the end), "N failed" and
        /// a triangle in `.error` when members ended badly, the edits' "+N −M" (right to left), chevron.
        static func group(_ group: ToolGroup, context: TranscriptLayoutContext) -> Header {
            let body = context.bodySize
            let meta = TranscriptType.size(.metadata, bodySize: context.bodySize)
            let gap = Double(Spacing.m)
            let line = LineGeometry(context: context)
            var trailing = Trailing(context: context, chevronSize: TranscriptType.size(.caption2, bodySize: context.bodySize))
            let summary = ToolGroupText.title(group)
            let latest = summary == ToolGroupText.header(group) ? ToolGroupText.latest(group) : nil
            var spoken = summary + (latest.map { ", " + $0 } ?? "")
            if let changes = ToolGroupText.changes(group) {
                trailing.text(changes.removedText, size: meta, role: .removed, spacing: 0)
                trailing.text(changes.addedText, size: meta, role: .added, spacing: Double(Spacing.xs))
                spoken += ", " + changes.addedText + " " + changes.removedText
            }
            if group.failedCount > 0 {
                let text = String(localized: "\(group.failedCount) failed", bundle: .module)
                let spacing = trailing.items.isEmpty ? 0 : Double(Spacing.s)
                trailing.text(text, size: meta, role: .error, spacing: spacing)
                trailing.symbol("exclamationmark.triangle.fill", size: meta, tint: .error, spacing: Double(Spacing.xs))
                spoken += ", " + text
            }
            let titleX = line.textX
            let font = TranscriptFonts.system(size: body)
            let string = NSMutableAttributedString(attributedString: TranscriptText.plain(summary, font: font))
            // #1508: the newest call's subject trails the counts, secondary.
            if let latest { string.append(TranscriptText.plain(" · " + latest, font: font, role: .secondary)) }
            let title = TextLayout(string, x: 0, width: max(trailing.left - gap - titleX, 1), lineSpacing: 0, maxLines: 1,
                                   truncation: .end)
            let height = max(line.slot, title.height, trailing.height)
            var decorations: [PieceLayout.Decoration] = [line.mark("square.stack", midY: height / 2)]
            var texts: [PieceLayout.PlacedText] = [.init(layout: title, origin: CGPoint(x: titleX, y: (height - title.height) / 2),
                                                         role: .body)]
            trailing.place(height: height, texts: &texts, decorations: &decorations)
            return Header(piece: PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: decorations),
                          height: height, chevron: trailing.chevron(height: height), label: spoken)
        }

        /// A group member's line (`ToolGroupText.entry`): the verb secondary, the subject primary, one line truncated in
        /// the middle, then the call's trailing; `indent` in from the leading edge (a live line sits under a header's title).
        static func entry(_ tool: ToolRow, context: TranscriptLayoutContext, indent: Double = 0) -> Header {
            let body = context.bodySize
            let gap = Double(Spacing.m)
            let entry = ToolGroupText.entry(tool)
            var spoken = [entry.verb, entry.subject].compactMap { $0 }.joined(separator: " ")
            let trailing = Self.trailing(ToolSummary(tool), tool: tool, context: context, spoken: &spoken)
            let font = TranscriptFonts.system(size: body)
            let string = NSMutableAttributedString()
            if let verb = entry.verb { string.append(TranscriptText.plain(verb + " ", font: font, role: .secondary)) }
            string.append(TranscriptText.plain(entry.subject, font: font))
            let title = TextLayout(string, x: 0, width: max(trailing.left - gap - indent, 1), lineSpacing: 0, maxLines: 1,
                                   truncation: .middle)
            let height = max(title.height, trailing.height)
            var decorations: [PieceLayout.Decoration] = []
            var texts: [PieceLayout.PlacedText] = [.init(layout: title, origin: CGPoint(x: indent, y: (height - title.height) / 2),
                                                         role: .body)]
            trailing.place(height: height, texts: &texts, decorations: &decorations)
            return Header(piece: PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: decorations),
                          height: height, chevron: trailing.chevron(height: height), label: spoken)
        }

        /// `SubagentBlock`'s: diamond, "Subagent" (medium), its summary (secondary, one line), trailing activity and
        /// spinner while running or a warning when failed, chevron.
        static func subagent(_ tool: ToolRow, context: TranscriptLayoutContext) -> Header {
            let body = context.bodySize
            let meta = TranscriptType.size(.metadata, bodySize: context.bodySize)
            let gap = Double(Spacing.m)
            var trailing = Trailing(context: context, chevronSize: TranscriptType.size(.caption2, bodySize: context.bodySize))
            let name = String(localized: "Subagent", bundle: .module)
            let summary = SubagentSummary.text(for: tool)
            var spoken = name + " " + summary
            if tool.isRunning {
                trailing.spinner()
                if let label = ToolActivityText.label(tool.activity) {
                    trailing.text(label, size: meta, role: .secondary, spacing: Double(Spacing.s))
                    spoken += ", " + label
                }
            } else if tool.isFailed {
                trailing.symbol("exclamationmark.triangle.fill", size: meta, tint: .error, spacing: 0)
                spoken += ", " + String(localized: "failed", bundle: .module)
            }
            let line = LineGeometry(context: context)
            let nameText = TextLayout(TranscriptText.plain(name, font: TranscriptFonts.weighted(size: body, weight: 0.23)),
                                      x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0)
            let nameX = line.textX
            let summaryX = nameX + (nameText.lines.first?.width ?? 0) + gap
            let summaryText = TextLayout(
                TranscriptText.plain(summary, font: TranscriptFonts.monospacedDigits(TranscriptFonts.system(size: body)),
                                     role: .secondary),
                x: 0, width: max(trailing.left - gap - summaryX, 1), lineSpacing: 0, maxLines: 1)
            let height = max(line.slot, nameText.height, summaryText.height, trailing.height)
            var decorations: [PieceLayout.Decoration] = [line.mark("diamond", midY: height / 2)]
            var texts: [PieceLayout.PlacedText] = [
                .init(layout: nameText, origin: CGPoint(x: nameX, y: (height - nameText.height) / 2), role: .body),
                .init(layout: summaryText, origin: CGPoint(x: summaryX, y: (height - summaryText.height) / 2), role: .body),
            ]
            trailing.place(height: height, texts: &texts, decorations: &decorations)
            return Header(piece: PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: decorations),
                          height: height, chevron: trailing.chevron(height: height), label: spoken)
        }

        private static func titleString(_ summary: ToolSummary, size: Double) -> NSAttributedString {
            let regular = TranscriptFonts.monospaced(size: size)
            guard let lead = summary.lead, summary.title.hasPrefix(lead) else {
                return TranscriptText.plain(summary.title, font: regular)
            }
            let out = NSMutableAttributedString(attributedString: TranscriptText.plain(
                lead, font: TranscriptFonts.monospaced(size: size, weight: 0.23)))
            out.append(TranscriptText.plain(String(summary.title.dropFirst(lead.count)), font: regular, role: .secondary))
            return out
        }
    }

    /// A header's trailing items, laid out right to left from the chevron (`Spacing.m` before it).
    struct Trailing {
        enum Item {
            case text(TextLayout)
            case symbol(String, size: Double, tint: SymbolSlot.Tint)
            case spinner
        }

        let context: TranscriptLayoutContext
        let chevronSize: Double
        /// Items right to left, each with its x and width.
        private(set) var items: [(Item, x: Double, width: Double)] = []
        /// Where the leftmost item starts.
        private(set) var left: Double

        init(context: TranscriptLayoutContext, chevronSize: Double) {
            self.context = context
            self.chevronSize = chevronSize
            left = context.width - chevronSize - Double(Spacing.m)
        }

        var height: Double {
            items.map { item, _, _ in
                switch item {
                case .text(let text): text.height
                case .symbol(_, let size, _): size
                case .spinner: ToolLayout.spinnerSize
                }
            }.max() ?? chevronSize
        }

        mutating func text(_ string: String, size: Double, role: TextRole, spacing: Double) {
            let font = TranscriptFonts.monospacedDigits(TranscriptFonts.system(size: size))
            let text = TextLayout(TranscriptText.plain(string, font: font, role: role), x: 0, width: .greatestFiniteMagnitude,
                                  lineSpacing: 0, maxLines: 1)
            push(.text(text), width: text.lines.first?.width ?? 0, spacing: spacing)
        }

        mutating func symbol(_ name: String, size: Double, tint: SymbolSlot.Tint, spacing: Double) {
            push(.symbol(name, size: size, tint: tint), width: size * StatusRowLayout.symbolWidthRatio, spacing: spacing)
        }

        mutating func spinner() { push(.spinner, width: ToolLayout.spinnerSize, spacing: 0) }

        /// `spacing` = the gap to the item on its right.
        private mutating func push(_ item: Item, width: Double, spacing: Double) {
            let right = items.isEmpty ? left : left - spacing
            items.append((item, right - width, width))
            left = right - width
        }

        func place(height: Double, texts: inout [PieceLayout.PlacedText], decorations: inout [PieceLayout.Decoration]) {
            for (item, x, width) in items {
                switch item {
                case .text(let text):
                    texts.append(.init(layout: text, origin: CGPoint(x: x, y: (height - text.height) / 2), role: .body))
                case .symbol(let name, let size, let tint):
                    decorations.append(.symbol(SymbolSlot(name: name, rect: CGRect(x: x, y: 0, width: width, height: height),
                                                          tint: tint, pointSize: size)))
                case .spinner:
                    let size = ToolLayout.spinnerSize
                    decorations.append(.spinner(CGRect(x: x, y: (height - size) / 2, width: size, height: size)))
                }
            }
        }

        func chevron(height: Double) -> CGRect {
            CGRect(x: context.width - chevronSize, y: (height - chevronSize) / 2, width: chevronSize, height: chevronSize)
        }
    }

    // MARK: Body

    /// What a call shows expanded (`ToolBody`): why it wasn't run (#812), then its Edit/Write diff, else its result
    /// (pictures, output, "Output truncated"; output only when it doesn't repeat the denial, #834), else its raw input;
    /// `Spacing.s` apart.
    struct Body {
        let tool: ToolRow
        let context: TranscriptLayoutContext

        func lay(into build: inout Build, from top: Double) {
            var y = top
            var first = true
            func next() {
                if !first { y += Double(Spacing.s) }
                first = false
            }
            if let denial = tool.denial {
                next()
                let font = TranscriptFonts.system(size: TranscriptType.size(.callout, bodySize: context.bodySize))
                let text = TextLayout(TranscriptText.plain(denial.text, font: font, role: .secondary), x: 0, width: context.width,
                                      lineSpacing: 0)
                build.add(PieceLayout(texts: [.init(layout: text, origin: .zero, role: .body)], quoteBar: nil, height: text.height),
                          at: CGPoint(x: 0, y: y))
                build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: 0, y: y, width: context.width, height: text.height),
                                                      text: denial.text))
                y += text.height
            }
            let blocks = UnifiedDiff.blocks(for: tool)
            if !blocks.isEmpty {
                for block in blocks {
                    next()
                    let language = Languages.canonical(block.path.map { ($0 as NSString).pathExtension })
                    let layout = DiffLayout.make(block, language: language, width: context.width, bodySize: context.bodySize,
                                                 root: context.diffRoot)
                    build.add(layout.header, at: CGPoint(x: 0, y: y))
                    build.add(layout.lines, at: CGPoint(x: 0, y: y + layout.header.height))
                    build.backdrops += ContentBlockFrame(context: context)
                        .backdrops(CGRect(x: 0, y: y, width: context.width, height: layout.height), clipsPieces: true)
                    if !layout.title.isEmpty {
                        build.regions.append(AccessibleRegion(id: nil, rect: layout.titleRect.offsetBy(dx: 0, dy: y),
                                                              text: layout.title))
                    }
                    build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: 0, y: y + layout.header.height,
                                                                               width: context.width, height: layout.lines.height),
                                                          text: layout.text))
                    y += layout.height
                }
            } else if let result = tool.result {
                if !pictures(of: result, width: context.width).isEmpty {
                    next()
                    y = addPictures(of: result, from: y, into: &build)
                }
                // A result repeating the denial's detail (#834) shows only above, in the denial.
                if result.leftOut == true {
                    next()
                    y = leftOutNote(result, top: y, into: &build)
                } else if !tool.resultRepeatsDenial {
                    next()
                    y = output(result, top: y, into: &build)
                }
            } else if tool.input != .null {
                next()
                // `RawJSONTile` without a caption: the JSON (caption mono, primary).
                let font = TranscriptFonts.monospaced(size: TranscriptType.size(.caption, bodySize: context.bodySize))
                y = block(TranscriptText.plain(tool.input.prettyPrinted, font: font, role: .primary), top: y,
                          cap: RawJSONTileMetrics.maxBodyHeight, into: &build)
            }
            // An empty body (no diff, result or input): the header toggles nothing but its chevron.
            build.y = first ? top - Double(Spacing.s) : y
        }

        /// The result's pictures from `top`, `Spacing.s` apart; returns the bottom.
        func addPictures(of result: ToolResult, from top: Double, into build: inout Build) -> Double {
            var y = top
            for (index, slot) in pictures(of: result, width: context.width).enumerated() {
                if index > 0 { y += Double(Spacing.s) }
                let rect = slot.rect.offsetBy(dx: 0, dy: y)
                build.add(PieceLayout(texts: [], quoteBar: nil, height: slot.rect.height, decorations: [.picture(slot)]),
                          at: CGPoint(x: 0, y: y))
                build.regions.append(context.linkingFiles
                    ? AccessibleRegion(id: slot.id, rect: rect, text: String(localized: "Open Picture", bundle: .module),
                                       kind: .picture(slot))
                    : AccessibleRegion(id: nil, rect: rect, text: String(localized: "Screenshot", bundle: .module)))
                y += slot.rect.height
            }
            return y
        }

        /// The result's text (clamped) in a content block, its "Output truncated" note under it, from `top`; returns
        /// the bottom.
        func output(_ result: ToolResult, top: Double, into build: inout Build) -> Double {
            let font = TranscriptFonts.monospaced(size: TranscriptType.codeSize(bodySize: context.bodySize))
            var y = block(TranscriptText.plain(result.content.trimmingBlankLines, font: font), top: top,
                          cap: ToolBodyMetrics.maxContentHeight, into: &build)
            guard result.showsTruncationNote else { return y }
            y += Double(Spacing.s)
            let caption = TranscriptFonts.system(size: TranscriptType.size(.caption, bodySize: context.bodySize))
            let string = String(localized: "Output truncated", bundle: .module)
            let note = TextLayout(TranscriptText.plain(string, font: caption, role: .secondary), x: 0, width: context.width,
                                  lineSpacing: 0)
            build.add(PieceLayout(texts: [.init(layout: note, origin: .zero, role: .body)], quoteBar: nil, height: note.height),
                      at: CGPoint(x: 0, y: y))
            build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: 0, y: y, width: context.width, height: note.height),
                                                  text: string))
            return y + note.height
        }

        /// `string` in a content block frame from `top` (`RawJSONTile`'s look): `RawJSONTileMetrics.padding` in, clamped
        /// at `cap` (the frame follows the clamp); returns the frame's bottom.
        private func block(_ string: NSAttributedString, top: Double, cap: Double, into build: inout Build) -> Double {
            let padding = Double(RawJSONTileMetrics.padding)
            let text = TextLayout(string, x: 0, width: max(context.width - 2 * padding, 1), lineSpacing: 0)
            let bottom = clamp(text, x: padding, top: top + padding, cap: cap, into: &build) + padding
            build.backdrops += ContentBlockFrame(context: context)
                .backdrops(CGRect(x: 0, y: top, width: context.width, height: bottom - top))
            return bottom
        }

        private func clamp(_ text: TextLayout, x: Double, top: Double, cap: Double, into build: inout Build) -> Double {
            ToolLayout.clamp(text, x: x, top: top, cap: cap, key: tool.id + ToolLayout.outputSuffix,
                             toggleID: "tool-output-\(tool.id)", context: context, into: &build)
        }

        /// The result's decodable pictures, each fitted in the row's width and `maxContentHeight` (as `ToolBody`'s
        /// `scaledToFit`); sized from the image's header, never decoded here.
        private func pictures(of result: ToolResult, width: Double) -> [PictureSlot] {
            var slots: [PictureSlot] = []
            for (index, picture) in (result.images ?? []).enumerated() {
                guard let size = ToolLayout.pixelSize(picture.data), size.width > 0, size.height > 0 else { continue }
                let scale = min(width / size.width, ToolBodyMetrics.maxContentHeight / size.height)
                let fitted = CGSize(width: size.width * scale, height: size.height * scale)
                slots.append(PictureSlot(rect: CGRect(origin: .zero, size: fitted), picture: picture,
                                         slot: "\(result.toolUseID)|\(index)", source: ToolFile.viewerSource(of: tool, data: picture.data),
                                         id: "tool-picture-\(tool.id)-\(slots.count)"))
            }
            return slots
        }
    }

    /// Show more and Show less, as `clamp` draws them.
    static func clampLabels(context: TranscriptLayoutContext) -> (more: TextLayout, less: TextLayout) {
        let labelFont = TranscriptFonts.system(size: TranscriptType.size(.callout, bodySize: context.bodySize))
        let label = { (string: String) in
            TextLayout(TranscriptText.plain(string, font: labelFont, role: .secondary), x: 0,
                       width: .greatestFiniteMagnitude, lineSpacing: 0)
        }
        let more = label(String(localized: "Show more", bundle: .module))
        let less = label(String(localized: "Show less", bundle: .module))
        return (more, less)
    }

    /// `text` at (`x`, `top`); taller than `cap`: a fold cuts it at `cap` (faded) with Show more / Show less under
    /// it. Returns the bottom (all open).
    static func clamp(_ text: TextLayout, x: Double, top: Double, cap: Double, key: String, toggleID: String,
                      context: TranscriptLayoutContext, into build: inout Build) -> Double {
        build.add(PieceLayout(texts: [.init(layout: text, origin: .zero, role: .body)], quoteBar: nil, height: text.height),
                  at: CGPoint(x: x, y: top))
        build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: x, y: top, width: context.width - 2 * x,
                                                                   height: text.height), text: text.string.string))
        guard text.height > cap + 0.5 else { return top + text.height }
        let (more, less) = clampLabels(context: context)
        let labelY = top + text.height + Double(Spacing.s)
        for (layout, expanded) in [(more, false), (less, true)] {
            build.add(PieceLayout(texts: [.init(layout: layout, origin: .zero, role: .chrome)], quoteBar: nil,
                                  height: layout.height),
                      at: CGPoint(x: x, y: labelY), shownWhen: FoldCondition(key: key, expanded: expanded))
        }
        let toggle = CGRect(x: x, y: labelY, width: max(more.lines.first?.width ?? 0, less.lines.first?.width ?? 0),
                            height: max(more.height, less.height))
        build.folds.append(Fold(key: key, expandsByDefault: false, start: top + cap, end: top + text.height,
                                toggle: toggle))
        build.regions.append(AccessibleRegion(id: toggleID, rect: toggle, text: less.string.string,
                                              kind: .toggle, collapsedText: more.string.string, key: key))
        return toggle.maxY
    }

    /// An image's pixel size from its header (no decode); nil: unreadable.
    static func pixelSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }
}

/// An Edit/Write/fileChange diff (`DiffBlock`, #851): a header strip (the file, relative to the session's folder, with
/// Open in Diff Tab when it is under it and Copy) over one row per line: an optional old/new line-number gutter (only
/// for a diff from hunks), its `+`/`−` mark (secondary, `gutterWidth`) and text (code mono, wrapped, highlighted for the
/// file's language up to `maxHighlightedLines`), `Spacing.m` in, added and removed lines on a wash. A hunk's `@@` range and
/// the no-newline marker are dimmed rows. The border is the block's backdrop.
enum DiffLayout {
    static let maxHighlightedLines = 2_000

    struct Result {
        let header: PieceLayout
        let lines: PieceLayout
        /// The header's file name as read, and where it sits (header-relative: it stops where the buttons start).
        let title: String
        let titleRect: CGRect
        /// What the lines read as: each behind its gutter mark, never its numbers.
        let text: String
        var height: Double { header.height + lines.height }
    }

    static func make(_ block: DiffBlock, language: String?, width: Double, bodySize: Double, root: String?) -> Result {
        let font = TranscriptFonts.monospaced(size: TranscriptType.codeSize(bodySize: bodySize))
        let padding = Double(Spacing.m)
        let gap = Double(Spacing.s)
        let numbered = block.hasNumbers
        let digits = block.lines.compactMap { [$0.oldNumber, $0.newNumber].compactMap { $0 }.max() }.max().map { String($0).count } ?? 1
        let numberWidth = numbered
            ? TextLayout(TranscriptText.plain(String(repeating: "9", count: digits), font: font, role: .secondary), x: 0,
                         width: .greatestFiniteMagnitude, lineSpacing: 0).lines.first?.width ?? 0
            : 0
        let newX = padding + numberWidth + gap
        let markX = numbered ? padding + 2 * numberWidth + 2 * gap : padding
        let textX = markX + ToolLayout.gutterWidth + gap
        let textWidth = max(width - textX - padding, 1)
        let highlights = language != nil && block.lines.count <= maxHighlightedLines
        var texts: [PieceLayout.PlacedText] = []
        var decorations: [PieceLayout.Decoration] = []
        var spoken: [String] = []
        var y = 0.0
        func number(_ value: Int?, rightEdge: Double) {
            guard let value else { return }
            let layout = TextLayout(TranscriptText.plain(String(value), font: font, role: .secondary), x: 0,
                                    width: .greatestFiniteMagnitude, lineSpacing: 0)
            texts.append(.init(layout: layout, origin: CGPoint(x: rightEdge - (layout.lines.first?.width ?? 0), y: y), role: .chrome))
        }
        for line in block.lines {
            switch line.kind {
            case .hunk, .note:
                let layout = TextLayout(TranscriptText.plain(line.text, font: font, role: .secondary), x: 0, width: textWidth + (textX - padding),
                                        lineSpacing: 0)
                texts.append(.init(layout: layout, origin: CGPoint(x: padding, y: y), role: .body))
                spoken.append(line.text)
                y += layout.height
                continue
            case .added, .removed, .context: break
            }
            let string = line.text.isEmpty ? " " : line.text
            let spans = highlights ? HighlightedText.highlighter.spans(for: line.text, language: language) : []
            let text = TextLayout(attributed(string, spans: spans, font: font), x: 0, width: textWidth, lineSpacing: 0)
            let mark = DiffMarks.mark(.init(line.kind))
            let gutter = TextLayout(TranscriptText.plain(mark, font: font, role: .secondary), x: 0,
                                    width: .greatestFiniteMagnitude, lineSpacing: 0)
            if numbered {
                number(line.oldNumber, rightEdge: padding + numberWidth)
                number(line.newNumber, rightEdge: newX + numberWidth)
            }
            let gutterX = markX + (ToolLayout.gutterWidth - (gutter.lines.first?.width ?? 0)) / 2
            texts.append(.init(layout: gutter, origin: CGPoint(x: gutterX, y: y), role: .body))
            texts.append(.init(layout: text, origin: CGPoint(x: textX, y: y), role: .body))
            switch line.kind {
            case .added: decorations.append(.fill(CGRect(x: 0, y: y, width: width, height: text.height), radius: 0, .diffAdded))
            case .removed:
                decorations.append(.fill(CGRect(x: 0, y: y, width: width, height: text.height), radius: 0, .diffRemoved))
            case .context, .hunk, .note: break
            }
            spoken.append(mark + " " + line.text)
            y += text.height
        }
        let title = block.displayPath(root: root) ?? ""
        let (strip, titleRect) = header(block, title: title, width: width, bodySize: bodySize, root: root)
        return Result(header: strip, lines: PieceLayout(texts: texts, quoteBar: nil, height: y, decorations: decorations),
                      title: title, titleRect: titleRect, text: spoken.joined(separator: "\n"))
    }

    /// The header strip: the file name (one line, chrome) and, trailing, Open in Diff Tab (a file under `root`) then Copy,
    /// each a header-high square (a code block's header row).
    private static func header(_ block: DiffBlock, title: String, width: Double, bodySize: Double,
                               root: String?) -> (PieceLayout, titleRect: CGRect) {
        let height = CodeBlockMetrics.headerRow
        let copy = CGRect(x: width - Double(Spacing.xs) - height, y: 0, width: height, height: height)
        var decorations: [PieceLayout.Decoration] = [.fill(CGRect(x: 0, y: 0, width: width, height: height), radius: 0, .quaternaryHalf)]
        var leftmost = copy.minX
        if block.isUnder(root: root), let path = block.path {
            let open = copy.offsetBy(dx: -height, dy: 0)
            decorations.append(.openDiff(open, path: path))
            leftmost = open.minX
        }
        decorations.append(.copyCode(copy, code: block.copyText))
        var texts: [PieceLayout.PlacedText] = []
        if !title.isEmpty {
            let font = TranscriptFonts.system(size: TranscriptType.size(.caption, bodySize: bodySize))
            let layout = TextLayout(TranscriptText.plain(title, font: font, role: .secondary), x: 0,
                                    width: max(leftmost - Double(Spacing.s) - Double(Spacing.m), 1), lineSpacing: 0, maxLines: 1)
            texts.append(.init(layout: layout, origin: CGPoint(x: Double(Spacing.m), y: (height - layout.height) / 2), role: .chrome))
        }
        return (PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: decorations),
                CGRect(x: 0, y: 0, width: leftmost, height: height))
    }

    /// `text` in `font`, each span's run in its syntax role (out-of-range spans skipped, as `HighlightedText`).
    static func attributed(_ text: String, spans: [HighlightSpan], font: CTFont) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: TranscriptText.plain(text, font: font))
        for span in spans where span.range.lowerBound >= 0 && span.range.upperBound <= out.length && !span.range.isEmpty {
            let role = TextRole.syntax(span.kind)
            guard role != .primary else { continue }
            out.addAttribute(.transcriptRole, value: role.rawValue,
                             range: NSRange(location: span.range.lowerBound, length: span.range.count))
        }
        return out
    }
}

/// A tool call's `file_path` and its extension (`ToolBody`, `ToolLayout`).
enum ToolFile {
    static func path(of tool: ToolRow) -> String? {
        ToolInput.path(tool.input)
    }

    /// What a click on a result picture shows: the thumbnail's bytes, but a generated image's saved original (#1310).
    static func viewerSource(of tool: ToolRow, data: Data) -> ImageViewerItem.Source {
        if tool.kind == .imageGeneration, let path = path(of: tool) { return .saved(path: path, thumbnail: data) }
        return .picture(data, path: path(of: tool))
    }

    static func fileExtension(of tool: ToolRow) -> String? {
        guard let path = ToolInput.path(tool.input) else { return nil }
        let ext = (path as NSString).pathExtension
        return ext.isEmpty ? nil : ext
    }
}

extension RowLayout {
    /// This row as folds only, to nest in a subagent: a one-toggle row (a thought) becomes a fold over its
    /// expanded-only pieces; nil when it can't be (a clamped prompt's collapsed-only pieces).
    func foldable() -> RowLayout? {
        guard let collapsedHeight else { return self }
        guard folds.isEmpty, collapsedToggle == nil, !pieces.contains(where: \.collapsedOnly), let toggle else { return nil }
        let end = pieces.filter(\.expandedOnly).map { $0.origin.y + $0.layout.height }.max() ?? height
        var chevron: CGRect?
        let moved = pieces.map { placed -> PlacedPiece in
            var placed = placed
            placed.expandedOnly = false
            for case .chevron(let rect) in placed.layout.decorations {
                chevron = rect.offsetBy(dx: placed.origin.x, dy: placed.origin.y)
            }
            let kept = placed.layout.decorations.filter { if case .chevron = $0 { false } else { true } }
            return PlacedPiece(layout: PieceLayout(texts: placed.layout.texts, quoteBar: placed.layout.quoteBar,
                                                   height: placed.layout.height, decorations: kept),
                               origin: placed.origin, quoteBarAbove: placed.quoteBarAbove, clipHeight: placed.clipHeight,
                               opacity: placed.opacity, shownWhen: placed.shownWhen)
        }
        var row = RowLayout(id: id, version: version, context: context, pieces: moved, height: height, pieceKeys: pieceKeys,
                            regions: regions.map { region in
                                // The fold hides what was expanded-only.
                                var region = region
                                region.expandedOnly = false
                                return region
                            })
        row.folds = [Fold(key: expansionID, expandsByDefault: false, start: end - (height - collapsedHeight), end: end,
                          toggle: toggle, chevron: chevron)]
        row.backdrops = backdrops
        row.streams = streams
        return row
    }

    /// This row fixed in its collapsed state, without its toggle (a nested row `foldable()` can't turn into a fold):
    /// collapsed-only pieces shown, expanded-only ones dropped, the collapsed height, regions where they sit collapsed.
    func settledCollapsed() -> RowLayout {
        let shown = pieces.filter { !$0.expandedOnly }.map { placed -> PlacedPiece in
            var placed = placed
            placed.collapsedOnly = false
            return placed
        }
        let kept = regions.filter { !$0.expandedOnly && !($0.kind == .toggle && $0.key == nil) }.map { region in
            AccessibleRegion(id: region.id, rect: region.rect(expanded: false), text: region.text(expanded: false),
                             kind: region.kind, key: region.key, onOff: region.onOff)
        }
        var row = RowLayout(id: id, version: version, context: context, pieces: shown, height: collapsedHeight ?? height,
                            pieceKeys: pieceKeys, regions: kept)
        row.folds = folds
        row.backdrops = backdrops
        row.streams = streams
        return row
    }

    /// A row without regions as one text element over its content (a nested reply).
    func textRegions() -> [AccessibleRegion] {
        guard let top = pieces.map({ $0.origin.y }).min() else { return [] }
        let bottom = pieces.map { $0.origin.y + $0.layout.height }.max() ?? top
        return [AccessibleRegion(id: nil, rect: CGRect(x: 0, y: top, width: context.width, height: bottom - top),
                                 text: Self.text(of: pieces))]
    }

    /// Pieces' text as one string: a list marker before its item's text, an image as its name, clipped content after.
    static func text(of pieces: [PlacedPiece]) -> String {
        pieces.map { piece in
            let texts = piece.layout.texts.sorted { $0.role == .marker && $1.role != .marker }.map(\.layout.string.string)
            let others = piece.layout.decorations.compactMap { decoration -> String? in
                switch decoration {
                case .image(let slot): slot.name
                case .clip(let slot): slot.text
                default: nil
                }
            }
            return (texts + others).joined(separator: " ")
        }.joined(separator: "\n")
    }
}
