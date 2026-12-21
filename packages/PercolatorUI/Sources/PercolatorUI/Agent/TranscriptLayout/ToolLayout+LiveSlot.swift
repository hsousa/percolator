import CoreGraphics
import CoreText
import Foundation
import PercolatorProtocol

/// The turn's live slot (#1316).
extension ToolLayout {
    /// The run as the turn's live line (#1316): closed, exactly the activity row's height (`StatusRowLayout.activity`),
    /// so swapping one for the other moves nothing: the bubbles, the run's call (`ToolGroup.liveCall`), the turn's time,
    /// "N failed", chevron; the call's job line under it. Opens to the run's entries (`ToolGroup.foldKey`), where the
    /// call's entry says its job: the slot's own copy goes (an inverted band of the same key).
    static func liveSlot(_ group: ToolGroup, live: ToolGroup.LiveSlot, version: Int, context: TranscriptLayoutContext,
                         pieces: TranscriptPieceCache, markdown: MarkdownBlockCache) -> RowLayout {
        let key = group.foldKey
        let line = StatusRowLayout.activityLine(context: context)
        let header = Header.live(group, live: live, line: line, context: context)
        if group.tools.isEmpty, case .thought(let id, let text, _)? = group.members.last {
            return thoughtSlot(id: id, text: text, header: header, line: line, version: version, context: context)
        }
        var build = Build(top: 0)
        build.add(header.piece, at: .zero)
        var headerBottom = header.height
        let top = headerBottom
        if let subtitle = group.liveSubtitle {
            headerBottom = addSubtitle(subtitle, into: &build, top: headerBottom, indent: line.textX, context: context)
        }
        if let call = group.liveCall, let job = call.job {
            headerBottom = addJobLine(job, into: &build, top: headerBottom, indent: line.textX, context: context,
                                      id: "tool-job-live-\(call.id)")
        }
        if headerBottom > top {
            let rect = CGRect(x: 0, y: top, width: context.width, height: headerBottom - top)
            build.folds.append(Fold(key: key, expandsByDefault: false, start: top, end: headerBottom, toggle: rect, inverted: true))
        }
        let stackEnd = addMembers(group, into: &build, top: headerBottom + Double(Spacing.s), version: version, context: context,
                                  pieces: pieces, markdown: markdown)
        let toggle = CGRect(x: 0, y: 0, width: context.width, height: header.height)
        build.folds.insert(Fold(key: key, expandsByDefault: false, start: headerBottom, end: stackEnd, toggle: toggle,
                                chevron: header.chevron), at: 0)
        build.regions.insert(AccessibleRegion(id: TurnActivity.rowID, rect: toggle, text: header.label, kind: .toggle, key: key), at: 0)
        return build.row(id: group.id, version: version, context: context, height: stackEnd)
    }

    /// The newest thought under the slot's line while a call runs (#1508, `ToolGroup.liveSubtitle`): one line,
    /// metadata size, secondary, cut at the end; region `turn-activity-thought`.
    private static func addSubtitle(_ text: String, into build: inout Build, top: Double, indent: Double,
                                    context: TranscriptLayoutContext) -> Double {
        let font = TranscriptFonts.system(size: TranscriptType.size(.metadata, bodySize: context.bodySize))
        let width = max(context.width - indent, 1)
        let layout = TextLayout(TranscriptText.plain(text, font: font, role: .secondary), x: 0, width: width, lineSpacing: 0,
                                maxLines: 1, truncation: .end)
        let y = top + ToolJobMetrics.gap
        build.add(PieceLayout(texts: [.init(layout: layout, origin: .zero, role: .body)], quoteBar: nil, height: layout.height),
                  at: CGPoint(x: indent, y: y))
        build.regions.append(AccessibleRegion(id: "turn-activity-thought", rect: CGRect(x: indent, y: y, width: width,
                                                                                         height: layout.height), text: text))
        return y + layout.height
    }

    /// A streaming thought as the live slot: the line, opening to the thought as its row shows it (behind the bar
    /// under the glyph), under the thought's own key so it stays open once the thought settles into its row. A thought
    /// of headlines (its last one is the line) or without text has nothing to open.
    private static func thoughtSlot(id: String, text: String, header: Header, line: StatusRowLayout.ActivityLine,
                                    version: Int, context: TranscriptLayoutContext) -> RowLayout {
        var build = Build(top: 0)
        build.add(header.piece, at: .zero)
        let toggle = CGRect(x: 0, y: 0, width: context.width, height: header.height)
        guard !text.isEmpty, ThoughtText.headlines(text) == nil else {
            build.regions.append(AccessibleRegion(id: TurnActivity.rowID, rect: toggle, text: header.label))
            return build.row(id: id, version: version, context: context, height: header.height)
        }
        let indent = line.textX
        let thought = TextLayout(
            ThinkingLayout.thoughtString(ThoughtText.styled(text), size: TranscriptType.thinkingSize(bodySize: context.bodySize)),
            x: 0, width: max(context.width - indent, 1), lineSpacing: TranscriptType.thinkingLineSpacing)
        let barX = (LineGeometry(context: context).slot - ThinkingLayout.barWidth) / 2
        let body = PieceLayout(texts: [.init(layout: thought, origin: CGPoint(x: indent, y: 0), role: .body)], quoteBar: nil,
                               height: thought.height,
                               decorations: [.thoughtBar(CGRect(x: barX, y: 0, width: ThinkingLayout.barWidth, height: thought.height))])
        let top = header.height + Double(Spacing.s)
        build.add(body, at: CGPoint(x: 0, y: top))
        let end = top + thought.height
        build.folds.append(Fold(key: id, expandsByDefault: false, start: header.height, end: end, toggle: toggle,
                                chevron: header.chevron))
        build.regions.append(AccessibleRegion(id: TurnActivity.rowID, rect: toggle, text: header.label, kind: .toggle, key: id))
        build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: indent, y: top, width: context.width - indent,
                                                                    height: thought.height),
                                              text: thought.string.string))
        return build.row(id: id, version: version, context: context, height: end)
    }
}

extension ToolLayout.Header {
    /// The live slot's line (#1316), `line` tall: bubbles, the call as its entry reads (or the newest thought after it,
    /// `ToolGroup.liveThought`, #1353), then right to left the
    /// chevron, "N failed", what holds the call (a waiting job, a permission check) and the turn's time.
    static func live(_ group: ToolGroup, live: ToolGroup.LiveSlot, line: StatusRowLayout.ActivityLine,
                     context: TranscriptLayoutContext) -> ToolLayout.Header {
        let meta = TranscriptType.size(.metadata, bodySize: context.bodySize)
        let gap = Double(Spacing.m)
        var trailing = ToolLayout.Trailing(context: context, chevronSize: TranscriptType.size(.caption2, bodySize: context.bodySize))
        let call = group.liveCall
        // A lone thought with nothing to say on one line is "Thinking…", as its row reads.
        let entry = group.liveThought.map { ToolGroupText.Entry(verb: nil, subject: $0) } ?? call.map(ToolGroupText.entry)
            ?? ToolGroupText.Entry(verb: nil, subject: TurnActivityRules.text(.thinking))
        var spoken = [entry.verb, entry.subject].compactMap { $0 }.joined(separator: " ")
        if group.failedCount > 0 {
            let text = String(localized: "\(group.failedCount) failed", bundle: #bundle)
            trailing.text(text, size: meta, role: .error, spacing: 0)
            trailing.symbol("exclamationmark.triangle.fill", size: meta, tint: .error, spacing: Double(Spacing.xs))
            spoken += ", " + text
        }
        if let call, call.isRunning {
            let waiting = ToolJobRules.status(of: call)
            let checking = call.activity?.checkingPermission == true ? ToolActivityText.label(call.activity) : nil
            if let status = waiting ?? checking {
                let spacing = trailing.items.isEmpty ? 0 : Double(Spacing.s)
                trailing.text(status, size: meta, role: waiting == nil ? .secondary : .waiting, spacing: spacing)
                spoken += ", " + status
            }
        }
        // The time is the cell's to draw each second: its widest common text is reserved.
        let sample = TextLayout(TranscriptText.plain(StatusRowLayout.elapsedSample,
                                                     font: TranscriptFonts.monospacedDigits(TranscriptFonts.system(size: meta))),
                                x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0)
        let timeX = trailing.left - (trailing.items.isEmpty ? 0 : Double(Spacing.s)) - (sample.lines.first?.width ?? 0)
        let titleX = line.textX
        let string = NSMutableAttributedString()
        let font = TranscriptFonts.system(size: context.bodySize)
        if let verb = entry.verb { string.append(TranscriptText.plain(verb + " ", font: font, role: .secondary)) }
        string.append(TranscriptText.plain(entry.subject, font: font))
        let title = TextLayout(string, x: 0, width: max((live.startedAt == nil ? trailing.left : timeX) - gap - titleX, 1),
                               lineSpacing: 0, maxLines: 1, truncation: .end)
        let height = line.height
        let titleY = (height - title.height) / 2
        var decorations: [PieceLayout.Decoration] = [
            .bubbles(line.bubbles),
        ]
        // Centred on the line like the trailing items and the chevron, not on the title's (larger) baseline.
        if let start = live.startedAt, let first = sample.lines.first {
            decorations.append(.elapsed(ElapsedSlot(x: timeX + first.width, baseline: (height - sample.height) / 2 + first.origin.y,
                                                    fontSize: meta, start: start, rightAligned: true)))
        }
        var texts: [PieceLayout.PlacedText] = [.init(layout: title, origin: CGPoint(x: titleX, y: titleY), role: .body)]
        trailing.place(height: height, texts: &texts, decorations: &decorations)
        return ToolLayout.Header(piece: PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: decorations),
                      height: height, chevron: trailing.chevron(height: height), label: spoken)
    }
}
