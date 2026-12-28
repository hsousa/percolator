#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI

/// Whether a row, tile or card at rest is one drawing (#1673) instead of as views: building a view per badge, text
/// and icon was most of what a scrolled frame cost. The views stay the ONE definition of the look: they draw a
/// selected row, a busy or failed tile or card, and everything `PanelDrawn` can't. No part has a tooltip of its own to lose:
/// the item's title is the one that shows wherever the pointer is.
enum PanelDrawn {
    /// Drawn heights come from the system font's lines: a script with taller ones (a fallback font) draws as views, and
    /// so does anything with a line break or an emoji.
    static func draws(_ text: String?) -> Bool {
        guard let text else { return true }
        return text.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F } || text.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x20 ..< 0x7F, 0xA0 ..< 0x250, 0x2010 ... 0x2015, 0x2018 ... 0x201F, 0x2022, 0x2026: true
            default: false
            }
        }
    }

    static func draws(_ accessories: [PanelAccessory]?) -> Bool {
        (accessories ?? []).allSatisfy { accessory in
            switch accessory {
            case .text(let text), .date(let text): draws(text)
            case .count, .symbol: true
            case .progress, .unknown: false
            }
        }
    }

    static func draws(_ badges: [PanelBadge]?) -> Bool { (badges ?? []).allSatisfy { draws($0.text) } }

    /// A list row's icon, title, subtitle, badges and accessories, side by side. Several text accessories shorten to the
    /// room they get, by a stack's rules: views.
    static func draws(_ row: PanelRow) -> Bool {
        draws(row.title) && draws(row.subtitle) && draws(row.badges) && draws(row.accessories) && texts(row.accessories) <= 1
            // Without a second line or an icon an accessory's symbol could be the tallest part.
            && (row.icon != nil || row.subtitle?.isEmpty == false || row.badges?.isEmpty == false || !hasSymbol(row.accessories))
    }

    static func draws(tile: PanelTile) -> Bool { draws(tile.title) && draws(tile.subtitle) && draws(tile.badges) }

    /// A card's title stays a view (it wraps); the lines under it draw. A text accessory shares its line's room with
    /// badges or several accessories by a stack's rules: views.
    static func draws(card: PanelTile) -> Bool {
        let badges = card.badges?.isEmpty == false, accessories = card.accessories ?? []
        return draws(card.subtitle) && draws(card.badges) && draws(accessories)
            && (badges || !hasSymbol(accessories)) && (texts(accessories) == 0 || (!badges && accessories.count <= 2))
    }

    private static func texts(_ accessories: [PanelAccessory]?) -> Int {
        (accessories ?? []).count { if case .text = $0 { true } else { false } }
    }

    private static func hasSymbol(_ accessories: [PanelAccessory]?) -> Bool {
        (accessories ?? []).contains { accessory in
            switch accessory {
            case .symbol: true
            case .count(_, let symbol): symbol != nil
            default: false
            }
        }
    }

    /// The line heights `Text` lays these styles out at (the Mac has no Dynamic Type).
    @MainActor static let headline = height(.headline), subheadline = height(.subheadline), caption = height(.caption1), callout = height(.callout)

    @MainActor private static func height(_ style: NSFont.TextStyle) -> CGFloat {
        NSLayoutManager().defaultLineHeight(for: .preferredFont(forTextStyle: style))
    }

    @MainActor static func badge(_ geometry: PanelGeometry) -> CGFloat { caption + 2 * geometry.badgeVerticalPadding }
}

/// `height` tall, as wide as it may be, drawn. An `Image`, not a `Canvas`: in a `List` a canvas alone costs as much as the
/// row around it, this a tenth (#1673).
private struct PanelDrawing: View {
    let height: CGFloat
    /// What accessibility finds in its place: without anything to read, the item around it leaves the tree. Nil: hidden,
    /// for an item with other views to read.
    var title: String?
    let draw: (GraphicsContext, CGSize) -> Void

    var body: some View {
        GeometryReader { proxy in
            Image(size: proxy.size) { context in draw(context, proxy.size) }
                .accessibilityRepresentation { if let title { Text(title) } }
        }
        .frame(height: height)
    }
}

extension EnvironmentValues {
    /// False: every item draws as views (tests compare the two).
    @Entry var panelDraws = true
}

/// Draws a panel item's parts where its views would stand.
struct PanelPen {
    let context: GraphicsContext
    let geometry: PanelGeometry
    let now: Date

    /// Views stand on whole pixels.
    private func pixel(_ value: CGFloat) -> CGFloat { (value * context.environment.displayScale).rounded() / context.environment.displayScale }

    private func resolve(_ text: Text) -> (text: GraphicsContext.ResolvedText, size: CGSize) {
        let resolved = context.resolve(text)
        return (resolved, resolved.measure(in: CGSize(width: CGFloat.infinity, height: .infinity)))
    }

    private func draw(_ text: GraphicsContext.ResolvedText, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        context.draw(text, in: CGRect(x: pixel(x), y: pixel(y), width: width, height: height))
    }

    /// At the drawing's own font.
    func icon(_ icon: PanelIcon, in slot: CGRect) {
        var image = context.resolve(Image(systemName: icon.symbol))
        image.shading = icon.role != nil || icon.tint != nil
            ? .color(PanelTint.colors(role: icon.role, tint: icon.tint).accent) : .style(.secondary)
        context.draw(image, in: CGRect(
            x: pixel(slot.midX - image.size.width / 2), y: pixel(slot.midY - image.size.height / 2), width: image.size.width, height: image.size.height))
    }

    func line(_ text: Text, in rect: CGRect) {
        draw(context.resolve(text), x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }

    // MARK: Badges

    private struct Badge {
        let text: GraphicsContext.ResolvedText
        let size: CGSize
        let fill: Color
    }

    private func badge(_ text: String, role: PanelRole?, tint: String?) -> Badge {
        let colors = PanelTint.colors(role: role, tint: tint)
        let (resolved, size) = resolve(Text(text).font(.caption.weight(.semibold)).foregroundStyle(colors.text))
        return Badge(
            text: resolved,
            size: CGSize(width: size.width + 2 * geometry.badgeHorizontalPadding, height: size.height + 2 * geometry.badgeVerticalPadding),
            fill: colors.fill)
    }

    private func badge(_ badge: PanelBadge) -> Badge { self.badge(badge.text, role: badge.role, tint: badge.tint) }
    private func badge(overflow count: Int) -> Badge { badge("+\(count)", role: .neutral, tint: nil) }

    private func draw(_ badge: Badge, x: CGFloat, midY: CGFloat, width: CGFloat) {
        let rect = CGRect(x: pixel(x), y: pixel(midY - badge.size.height / 2), width: width, height: badge.size.height)
        context.fill(Capsule().path(in: rect), with: .color(badge.fill))
        draw(
            badge.text, x: rect.minX + geometry.badgeHorizontalPadding, y: rect.minY + geometry.badgeVerticalPadding,
            width: width - 2 * geometry.badgeHorizontalPadding, height: rect.height - 2 * geometry.badgeVerticalPadding)
    }

    /// A tile's or card's badges (`PanelBadges`) in the room from `x` to `end`, at its `trailing` edge or its start. Without
    /// room for all, the wider ones shorten as in a stack: each takes up to an equal share of what the narrower ones left.
    func badges(_ badges: [PanelBadge], from x: CGFloat, to end: CGFloat, midY: CGFloat, trailing: Bool) {
        guard !badges.isEmpty else { return }
        let (shown, overflow) = geometry.visibleBadges(badges.count)
        let drawn = badges.prefix(shown).map(badge) + (overflow > 0 ? [badge(overflow: overflow)] : [])
        var widths = drawn.map(\.size.width)
        let gaps = Spacing.xs * CGFloat(drawn.count - 1)
        var room = max(0, end - x - gaps)
        if widths.reduce(0, +) > room {
            for (order, index) in widths.indices.sorted(by: { (widths[$0], $0) < (widths[$1], $1) }).enumerated() {
                let share = room / CGFloat(drawn.count - order)
                if widths[index] > share { widths[index] = shortened(drawn[index], to: share) }
                room -= widths[index]
            }
        }
        var x = trailing ? end - widths.reduce(gaps, +) : x
        for (badge, width) in zip(drawn, widths) {
            draw(badge, x: x, midY: midY, width: width)
            x += width + Spacing.xs
        }
    }

    /// Shortened text is narrower than the room it was given.
    private func shortened(_ badge: Badge, to width: CGFloat) -> CGFloat {
        let padding = 2 * geometry.badgeHorizontalPadding
        return badge.text.measure(in: CGSize(width: max(0, width - padding), height: badge.size.height)).width + padding
    }

    /// A row's subtitle and badges (`PanelSubtitleLine`), folding by the same rule.
    func subtitleLine(_ subtitle: String?, _ badges: [PanelBadge], rowWidth: CGFloat, x: CGFloat, midY: CGFloat, width: CGFloat) {
        let text = subtitle?.isEmpty == false
            ? subtitle.map { resolve(Text($0).font(.subheadline).foregroundStyle(.secondary)) } : nil
        var x = x
        guard !badges.isEmpty else {
            if let text { draw(text.text, x: x, y: midY - text.size.height / 2, width: min(text.size.width, width), height: text.size.height) }
            return
        }
        let built = badges.prefix(PanelListRules.badgeLimit(count: badges.count, width: rowWidth, geometry: geometry)).map(badge)
        let widths = built.map(\.size.width)
        let overflow = { (shown: Int) in badge(overflow: badges.count - shown).size.width }
        let shown = PanelListRules.badgesShown(
            of: badges.count, badges: widths, overflow: overflow, subtitle: text?.size.width, width: width, geometry: geometry)
        let taken = PanelListRules.badgesWidth(widths, shown: shown, of: badges.count, overflow: overflow)
        if let text {
            let room = max(0, min(text.size.width, width - Spacing.s - taken))
            draw(text.text, x: x, y: midY - text.size.height / 2, width: room, height: text.size.height)
            x += room + Spacing.s
        }
        for index in 0 ..< shown {
            // Alone on the line, the last badge left truncates rather than run past the edge.
            let room = text == nil && shown == 1 ? max(0, width - (taken - widths[0])) : .infinity
            let drawn = min(widths[index], room)
            draw(built[index], x: x, midY: midY, width: drawn)
            x += drawn + Spacing.xs
        }
        if shown < badges.count {
            let more = badge(overflow: badges.count - shown)
            draw(more, x: x, midY: midY, width: more.size.width)
        }
    }

    // MARK: Accessories

    /// Draws `PanelAccessoryView`s ending at `trailing`, `spacing` apart; returns where they start (nil without any).
    @discardableResult
    func accessories(_ accessories: [PanelAccessory], trailing: CGFloat, midY: CGFloat, spacing: CGFloat) -> CGFloat? {
        var x = trailing
        for accessory in accessories.reversed() {
            if x != trailing { x -= spacing }
            for part in parts(of: accessory).reversed() {
                let width = min(part.size.width, part.maxWidth)
                x -= width
                draw(part.text, x: x, y: midY - part.size.height / 2, width: width, height: part.size.height)
                x -= part.gap
            }
        }
        return accessories.isEmpty ? nil : x
    }

    private struct Part {
        let text: GraphicsContext.ResolvedText
        let size: CGSize
        var maxWidth: CGFloat = .infinity
        /// Before it.
        var gap: CGFloat = 0
    }

    private func part(_ text: Text) -> Part {
        let (resolved, size) = resolve(text.font(.callout).foregroundStyle(.secondary))
        return Part(text: resolved, size: size)
    }

    private func parts(of accessory: PanelAccessory) -> [Part] {
        switch accessory {
        case .text(let text):
            var part = part(Text(text))
            part.maxWidth = geometry.accessoryTextMaxWidth
            return [part]
        case .date(let iso):
            return [part(Text(PanelText.shortRelative(iso, now: now) ?? iso))]
        case .count(let count, let symbol):
            var number = part(Text("\(count)").monospacedDigit())
            guard let symbol else { return [number] }
            number.gap = Spacing.xxs
            return [part(Text(Image(systemName: symbol))), number]
        case .symbol(let symbol, _):
            return [part(Text(Image(systemName: symbol)))]
        case .progress, .unknown:
            return []
        }
    }
}

/// A list row's icon and inline text, badges and accessories, drawn (`PanelRowView.inline`).
struct PanelDrawnRow: View {
    let row: PanelRow
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelRowWidth) private var rowWidth
    @Environment(\.panelNow) private var now

    var body: some View {
        let hasLine = row.subtitle?.isEmpty == false || row.badges?.isEmpty == false
        let lineHeight = max(row.subtitle?.isEmpty == false ? PanelDrawn.subheadline : 0, row.badges?.isEmpty == false ? PanelDrawn.badge(geometry) : 0)
        let textHeight = PanelDrawn.headline + (hasLine ? Spacing.xxs + lineHeight : 0)
        let height = max(textHeight, row.icon == nil ? 0 : geometry.iconSlot, row.accessories?.isEmpty == false ? PanelDrawn.callout : 0)
        PanelDrawing(height: height, title: row.title) { [row, geometry, rowWidth, now] context, size in
            let pen = PanelPen(context: context, geometry: geometry, now: now ?? .now)
            var x: CGFloat = 0
            if let icon = row.icon {
                pen.icon(icon, in: CGRect(x: 0, y: (size.height - geometry.iconSlot) / 2, width: geometry.iconSlot, height: geometry.iconSlot))
                x = geometry.iconSlot + geometry.rowSpacing
            }
            let end = pen.accessories(row.accessories ?? [], trailing: size.width, midY: size.height / 2, spacing: geometry.rowSpacing)
            let width = max(0, (end.map { $0 - geometry.rowSpacing } ?? size.width) - x)
            let top = (size.height - textHeight) / 2
            pen.line(Text(row.title).font(.headline), in: CGRect(x: x, y: top, width: width, height: PanelDrawn.headline))
            if hasLine {
                pen.subtitleLine(
                    row.subtitle, row.badges ?? [], rowWidth: rowWidth, x: x,
                    midY: top + PanelDrawn.headline + Spacing.xxs + lineHeight / 2, width: width)
            }
        }
    }
}

/// A grid tile's content, drawn.
struct PanelDrawnTile: View {
    let tile: PanelTile
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelNow) private var now

    var body: some View {
        let top = max(geometry.iconSlot, PanelDrawn.badge(geometry))
        PanelDrawing(height: top + 2 * Spacing.s + 2 * PanelDrawn.headline + PanelDrawn.subheadline, title: tile.title) { [tile, geometry, now] context, size in
            let pen = PanelPen(context: context, geometry: geometry, now: now ?? .now)
            if let icon = tile.icon { pen.icon(icon, in: CGRect(x: 0, y: 0, width: geometry.iconSlot, height: geometry.iconSlot)) }
            let start = tile.icon == nil ? 0 : geometry.iconSlot + Spacing.s
            pen.badges(tile.badges ?? [], from: start + Spacing.s, to: size.width, midY: PanelDrawn.badge(geometry) / 2, trailing: true)
            pen.line(Text(tile.title).font(.headline), in: CGRect(x: 0, y: top + Spacing.s, width: size.width, height: 2 * PanelDrawn.headline))
            if let subtitle = tile.subtitle {
                pen.line(
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary),
                    in: CGRect(x: 0, y: size.height - PanelDrawn.subheadline, width: size.width, height: PanelDrawn.subheadline))
            }
        }
        .font(.title2)
    }
}

/// A board card's content: its icon and title as views, the lines under them drawn.
struct PanelDrawnCard: View {
    let card: PanelTile
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelNow) private var now

    var body: some View {
        let badges = card.badges ?? [], accessories = card.accessories ?? []
        let subtitle = card.subtitle == nil ? 0 : Spacing.xs + PanelDrawn.subheadline
        let bottom = max(badges.isEmpty ? 0 : PanelDrawn.badge(geometry), accessories.isEmpty ? 0 : PanelDrawn.callout)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                if let icon = card.icon { PanelIconView(icon: icon) }
                Text(card.title).font(.headline).lineLimit(3)
                Spacer(minLength: 0)
            }
            PanelDrawing(height: subtitle + (bottom > 0 ? Spacing.xs + bottom : 0)) { [card, geometry, now] context, size in
                let pen = PanelPen(context: context, geometry: geometry, now: now ?? .now)
                if let subtitle = card.subtitle {
                    pen.line(
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary),
                        in: CGRect(x: 0, y: Spacing.xs, width: size.width, height: PanelDrawn.subheadline))
                }
                let end = pen.accessories(accessories, trailing: size.width, midY: size.height - bottom / 2, spacing: Spacing.s)
                pen.badges(
                    badges, from: 0, to: end.map { $0 - 2 * Spacing.s } ?? size.width - Spacing.s, midY: size.height - bottom / 2, trailing: false)
            }
        }
    }
}
#endif
