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
        let top = TranscriptRowInsets.replyTop
        let key = group.foldKey
        let line = StatusRowLayout.activityLine(context: context)
        let textX = line.mark + Double(Spacing.s)
        let header = Header.live(group, live: live, line: line, context: context)
        var build = Build(top: top)
        build.add(header.piece, at: CGPoint(x: 0, y: top))
        var headerBottom = top + header.height
        if let call = group.liveCall, let job = call.job {
            let top = headerBottom
            headerBottom = addJobLine(job, into: &build, top: top, indent: textX, context: context,
                                      id: "tool-job-live-\(call.id)")
            let rect = CGRect(x: 0, y: top, width: context.width, height: headerBottom - top)
            build.folds.append(Fold(key: key, expandsByDefault: false, start: top, end: headerBottom, toggle: rect, inverted: true))
        }
        let stackEnd = addMembers(group, into: &build, top: headerBottom + Double(Spacing.s), version: version, context: context,
                                  pieces: pieces, markdown: markdown)
        let toggle = CGRect(x: 0, y: top, width: context.width, height: header.height)
        build.folds.insert(Fold(key: key, expandsByDefault: false, start: headerBottom, end: stackEnd, toggle: toggle,
                                chevron: header.chevron.offsetBy(dx: 0, dy: top)), at: 0)
        build.regions.insert(AccessibleRegion(id: TurnActivity.rowID, rect: toggle, text: header.label, kind: .toggle, key: key), at: 0)
        return build.row(id: group.id, version: version, context: context, height: stackEnd + top)
    }
}

extension ToolLayout.Header {
    /// The live slot's line (#1316), `line` tall: bubbles, the call as its entry reads, then right to left the
    /// chevron, "N failed", what holds the call (a waiting job, a permission check) and the turn's time.
    static func live(_ group: ToolGroup, live: ToolGroup.LiveSlot, line: StatusRowLayout.ActivityLine,
                     context: TranscriptLayoutContext) -> ToolLayout.Header {
        let callout = TranscriptType.size(.callout, bodySize: context.bodySize)
        let meta = TranscriptType.size(.metadata, bodySize: context.bodySize)
        let gap = Double(Spacing.m)
        var trailing = ToolLayout.Trailing(context: context, chevronSize: TranscriptType.size(.caption2, bodySize: context.bodySize))
        let call = group.liveCall
        let entry = call.map(ToolGroupText.entry)
        var spoken = [entry?.verb, entry?.subject].compactMap { $0 }.joined(separator: " ")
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
        let titleX = line.mark + Double(Spacing.s)
        let string = NSMutableAttributedString()
        let font = TranscriptFonts.system(size: callout)
        if let verb = entry?.verb { string.append(TranscriptText.plain(verb + " ", font: font, role: .secondary)) }
        string.append(TranscriptText.plain(entry?.subject ?? "", font: font))
        let title = TextLayout(string, x: 0, width: max((live.startedAt == nil ? trailing.left : timeX) - gap - titleX, 1),
                               lineSpacing: 0, maxLines: 1, truncation: .middle)
        let height = line.height
        let titleY = (height - title.height) / 2
        var decorations: [PieceLayout.Decoration] = [
            .bubbles(CGRect(x: 0, y: (height - line.mark) / 2, width: line.mark, height: line.mark)),
        ]
        if let start = live.startedAt, let first = title.lines.first {
            decorations.append(.elapsed(ElapsedSlot(x: timeX + (sample.lines.first?.width ?? 0), baseline: titleY + first.origin.y,
                                                          fontSize: meta, start: start, rightAligned: true)))
        }
        var texts: [PieceLayout.PlacedText] = [.init(layout: title, origin: CGPoint(x: titleX, y: titleY), role: .body)]
        trailing.place(height: height, texts: &texts, decorations: &decorations)
        return ToolLayout.Header(piece: PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: decorations),
                      height: height, chevron: trailing.chevron(height: height), label: spoken)
    }
}
