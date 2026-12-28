import CoreGraphics
import Foundation

extension StatusRowLayout {
    /// A turn's fold (#1508), a line: a clock mark (running or not; a woken turn's bell), "Worked for 4m 12s" (body
    /// size, secondary, monospaced digits), then trailing the steps (none: no count), the edits' "+N −M", "N failed"
    /// with a triangle, and the chevron. The whole line toggles the
    /// fold's key (its id; `TurnFoldInsertion` re-runs on it); hovering it shows when the turn started or finished, and
    /// its cost.
    static func turnFold(_ fold: TurnFold, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let meta = TranscriptType.size(.metadata, bodySize: context.bodySize)
        let gap = Double(Spacing.m)
        let line = LineGeometry(context: context)
        var trailing = ToolLayout.Trailing(context: context, chevronSize: TranscriptType.size(.caption2, bodySize: context.bodySize))
        let title = TurnFoldText.title(fold)
        var spoken = title
        if fold.failed > 0 {
            let text = String(localized: "\(fold.failed) failed", bundle: .module)
            trailing.text(text, size: meta, role: .error, spacing: 0)
            trailing.symbol("exclamationmark.triangle.fill", size: meta, tint: .error, spacing: Double(Spacing.xs))
        }
        if let changes = fold.changes {
            trailing.text(changes.removedText, size: meta, role: .removed, spacing: trailing.items.isEmpty ? 0 : Double(Spacing.s))
            trailing.text(changes.addedText, size: meta, role: .added, spacing: Double(Spacing.xs))
        }
        if let steps = TurnFoldText.steps(fold) {
            trailing.text(steps, size: meta, role: .secondary, spacing: trailing.items.isEmpty ? 0 : Double(Spacing.s))
            spoken += ", " + steps
        }
        if let changes = fold.changes { spoken += ", " + changes.addedText + " " + changes.removedText }
        if fold.failed > 0 { spoken += ", " + String(localized: "\(fold.failed) failed", bundle: .module) }
        let font = TranscriptFonts.monospacedDigits(TranscriptFonts.system(size: context.bodySize))
        // A running turn's time ticks after "Working" (the cell draws it each second, from `elapsedThreshold` on).
        let ticking = fold.isLive ? fold.startedAt : nil
        let sample = TextLayout(TranscriptText.plain(elapsedSample, font: font, role: .secondary), x: 0,
                                width: .greatestFiniteMagnitude, lineSpacing: 0)
        let reserve = ticking == nil ? 0 : Double(Spacing.s) + (sample.lines.first?.width ?? 0)
        let text = TextLayout(TranscriptText.plain(title, font: font, role: .secondary), x: 0,
                              width: max(trailing.left - gap - line.textX - reserve, 1), lineSpacing: 0, maxLines: 1, truncation: .end)
        let height = max(line.slot, text.height, trailing.height)
        var decorations: [PieceLayout.Decoration] = [
            line.mark(TurnFoldText.symbol(fold), tint: .secondary, midY: height / 2),
        ]
        if let start = ticking, let first = text.lines.first {
            decorations.append(.elapsed(ElapsedSlot(x: line.textX + PromptLayout.inkWidth(text) + Double(Spacing.s),
                                                    baseline: (height - text.height) / 2 + first.origin.y,
                                                    fontSize: context.bodySize, start: start)))
        }
        var texts: [PieceLayout.PlacedText] = [.init(layout: text, origin: CGPoint(x: line.textX, y: (height - text.height) / 2),
                                                     role: .body)]
        trailing.place(height: height, texts: &texts, decorations: &decorations)
        let rect = CGRect(x: 0, y: 0, width: context.width, height: height)
        if let tip = TurnFoldText.tooltip(fold, showsCost: context.showsCost) { decorations.append(.toolTip(rect, tip)) }
        var build = ToolLayout.Build(top: 0)
        build.add(PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: decorations), at: CGPoint(x: 0, y: 0))
        // All its work is in view (#1668): a plain line, the chevron's place kept so the counts don't move.
        guard fold.opens else {
            build.regions.append(AccessibleRegion(id: fold.id, rect: rect, text: spoken))
            return build.row(id: fold.id, version: version, context: context, height: height)
        }
        // An empty fold: its key's chevron and toggle; what it hides are rows of their own.
        build.folds.append(Fold(key: fold.id, expandsByDefault: false, start: height, end: height, toggle: rect,
                                chevron: trailing.chevron(height: height)))
        build.regions.append(AccessibleRegion(id: fold.id, rect: rect, text: spoken, kind: .toggle, key: fold.id))
        return build.row(id: fold.id, version: version, context: context, height: height)
    }
}
