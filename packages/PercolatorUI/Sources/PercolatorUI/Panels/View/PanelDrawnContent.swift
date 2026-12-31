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

    /// The same in a narrow row (#1676). One with a body (it wraps), or whose accessories may have to go under the subtitle's
    /// line or shorten, draws as views: only its width says how.
    static func draws(stacked row: PanelRow, depth: Int, in room: PanelRowRoom, geometry: PanelGeometry) -> Bool {
        let rest = PanelListRules.stackedAccessories(row.accessories ?? []).rest
        guard row.body?.isEmpty != false, draws(row.title), draws(row.subtitle), draws(row.badges), draws(row.accessories), texts(rest) <= 1,
              row.badges?.isEmpty == false || !hasSymbol(rest) else { return false }
        guard !rest.isEmpty else { return true }
        let line = row.subtitle?.isEmpty == false || row.badges?.isEmpty == false ? geometry.subtitleMinWidth : 0
        // More than each takes: the list's insets, the disclosure, check, icon and mark slots, a digit, a symbol.
        let slots = 6 * (geometry.iconSlot + geometry.rowSpacing) + geometry.outlineInset(depth: depth)
        let accessories = rest.reduce(0) { width, accessory in
            let own: CGFloat = switch accessory {
            case .text: geometry.accessoryTextMaxWidth
            case .count(let count, let symbol): CGFloat("\(count)".count) * 10 + (symbol == nil ? 0 : 28)
            default: 28
            }
            return width + geometry.rowSpacing + own
        }
        return slots + line + accessories <= room.leastWidth
    }

    /// A table row's icon, title and subtitle.
    static func draws(titleOf row: PanelRow) -> Bool { draws(row.title) && draws(row.subtitle) }

    /// A table row's cells without an action. A text beside badges shares their room by a stack's rules: views.
    static func draws(cellsOf row: PanelRow, columns: [PanelTableLayout.Column]) -> Bool {
        columns.allSatisfy { column in
            guard let cell = row.cells?[column.id], cell.action == nil || row.disabled == true || cell.action?.disabled == true else { return true }
            if cell.value == nil, cell.badges?.isEmpty != false { return draws(cell.action?.title) }
            return draws(cell.value.map { [$0] }) && draws(cell.badges) && (cell.badges?.isEmpty != false || texts(cell.value.map { [$0] }) == 0)
        }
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

    /// Where a callout's middle is in a line whose baseline a headline sets.
    @MainActor static let calloutMiddle = NSFont.preferredFont(forTextStyle: .headline).ascender
        - NSFont.preferredFont(forTextStyle: .callout).ascender + callout / 2

    @MainActor private static func height(_ style: NSFont.TextStyle) -> CGFloat {
        NSLayoutManager().defaultLineHeight(for: .preferredFont(forTextStyle: style))
    }

    /// A table row's one line, whatever it holds.
    @MainActor static func tableRow(_ geometry: PanelGeometry) -> CGFloat { max(headline, callout, geometry.iconSlot, badge(geometry)) }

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

/// What a drawn item resolved, kept while only its size changes (#1676): a resize step draws every visible item again, and
/// resolving was most of it. Dropped once anything it was resolved for changes.
@MainActor final class PanelResolved {
    enum Part: Hashable {
        case title(String), subtitle(String), badge(String, PanelRole?, String?), text(String), date(String), count(Int), symbol(String)
    }
    enum Item: Equatable { case row(PanelRow), tile(PanelTile) }
    private struct Surroundings: Equatable {
        var item: Item
        var scheme: ColorScheme, contrast: ColorSchemeContrast, scale: CGFloat, font: Font?, type: DynamicTypeSize, weight: LegibilityWeight?, now: Date
    }
    var probe: PanelProbe?
    private var surroundings: Surroundings?
    private var texts: [Part: GraphicsContext.ResolvedText] = [:]
    private var sizes: [Part: CGSize] = [:]
    private var images: [PanelIcon: GraphicsContext.ResolvedImage] = [:]
    /// The row last drawn in one, and how wide its parts are: nil until it is drawn again.
    private var whole: (drawing: PanelRowDrawing, widths: PanelRowDrawing.Whole?)?

    func whole(of drawing: PanelRowDrawing) -> PanelRowDrawing.Whole? { whole?.drawing == drawing ? whole?.widths : nil }

    /// Measured from the second time on: most rows are drawn once, as they scroll in.
    func drew(_ drawing: PanelRowDrawing, whole widths: () -> PanelRowDrawing.Whole) {
        whole = (drawing, whole?.drawing == drawing ? widths() : nil)
    }

    /// A table row's title and subtitle, as wide as drawn whole; nil until drawn twice.
    private var title: (row: PanelRow, width: CGFloat, again: Bool)?

    func titleWidth(of row: PanelRow) -> CGFloat? { title.flatMap { $0.again && $0.row == row ? $0.width : nil } }

    func drew(titleOf row: PanelRow, width: CGFloat) { title = (row, width, title?.row == row) }

    /// Before each drawing.
    func prepare(for item: Item, in environment: EnvironmentValues, now: Date) {
        let new = Surroundings(
            item: item, scheme: environment.colorScheme, contrast: environment.colorSchemeContrast, scale: environment.displayScale, font: environment.font,
            type: environment.dynamicTypeSize, weight: environment.legibilityWeight, now: now)
        if new != surroundings { (surroundings, texts, sizes, images) = (new, [:], [:], [:]) }
    }

    func text(_ part: Part, _ resolve: () -> GraphicsContext.ResolvedText) -> GraphicsContext.ResolvedText {
        if let kept = texts[part] { return kept }
        let new = resolve()
        probe?.resolved += 1
        texts[part] = new
        return new
    }

    /// How large the whole of `text` is.
    func size(_ part: Part, of text: GraphicsContext.ResolvedText) -> CGSize {
        if let kept = sizes[part] { return kept }
        let new = text.measure(in: CGSize(width: CGFloat.infinity, height: .infinity))
        sizes[part] = new
        return new
    }

    func image(_ icon: PanelIcon, _ resolve: () -> GraphicsContext.ResolvedImage) -> GraphicsContext.ResolvedImage {
        if let kept = images[icon] { return kept }
        let new = resolve()
        probe?.resolved += 1
        images[icon] = new
        return new
    }
}

/// Draws a panel item's parts where its views would stand.
@MainActor struct PanelPen {
    let context: GraphicsContext
    let geometry: PanelGeometry
    let now: Date
    let resolved: PanelResolved

    init(context: GraphicsContext, item: PanelResolved.Item, geometry: PanelGeometry, now: Date?, resolved: PanelResolved) {
        let now = now ?? .now
        (self.context, self.geometry, self.now, self.resolved) = (context, geometry, now, resolved)
        resolved.prepare(for: item, in: context.environment, now: now)
    }

    /// Views stand on whole pixels.
    private func pixel(_ value: CGFloat) -> CGFloat { (value * context.environment.displayScale).rounded() / context.environment.displayScale }

    private func resolve(_ part: PanelResolved.Part, _ text: () -> Text) -> (text: GraphicsContext.ResolvedText, size: CGSize) {
        let text = resolved.text(part) { context.resolve(text()) }
        return (text, resolved.size(part, of: text))
    }

    private func draw(_ text: GraphicsContext.ResolvedText, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        context.draw(text, in: CGRect(x: pixel(x), y: pixel(y), width: width, height: height))
    }

    /// At the drawing's own font.
    func icon(_ icon: PanelIcon, in slot: CGRect) {
        let image = resolved.image(icon) {
            var image = context.resolve(Image(systemName: icon.symbol))
            image.shading = icon.role != nil || icon.tint != nil
                ? .color(PanelTint.colors(role: icon.role, tint: icon.tint).accent) : .style(.secondary)
            return image
        }
        context.draw(image, in: CGRect(
            x: pixel(slot.midX - image.size.width / 2), y: pixel(slot.midY - image.size.height / 2), width: image.size.width, height: image.size.height))
    }

    private func title(_ title: String) -> GraphicsContext.ResolvedText {
        resolved.text(.title(title)) { context.resolve(Text(title).font(.headline)) }
    }

    func title(_ title: String, in rect: CGRect) { line(self.title(title), in: rect) }

    func wholeWidth(ofTitle title: String) -> CGFloat { resolved.size(.title(title), of: self.title(title)).width }

    private func subtitle(_ subtitle: String) -> GraphicsContext.ResolvedText {
        resolved.text(.subtitle(subtitle)) { context.resolve(Text(subtitle).font(.subheadline).foregroundStyle(.secondary)) }
    }

    func subtitle(_ subtitle: String, in rect: CGRect) { line(self.subtitle(subtitle), in: rect) }

    func wholeWidth(ofSubtitle subtitle: String) -> CGFloat { resolved.size(.subtitle(subtitle), of: self.subtitle(subtitle)).width }

    private func line(_ text: GraphicsContext.ResolvedText, in rect: CGRect) {
        draw(text, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }

    // MARK: Badges

    private struct Badge {
        let text: GraphicsContext.ResolvedText
        let size: CGSize
        let fill: Color
    }

    private func badge(_ text: String, role: PanelRole?, tint: String?) -> Badge {
        let colors = PanelTint.colors(role: role, tint: tint)
        let (resolved, size) = resolve(.badge(text, role, tint)) { Text(text).font(.caption.weight(.semibold)).foregroundStyle(colors.text) }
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

    /// A row's subtitle and badges (`PanelSubtitleLine`), folding by the same rule. Returns how wide it is with nothing
    /// shortened or folded.
    func subtitleLine(_ subtitle: String?, _ badges: [PanelBadge], badgeWidth: CGFloat, x: CGFloat, midY: CGFloat, width: CGFloat) -> CGFloat {
        let text = subtitle?.isEmpty == false
            ? subtitle.map { subtitle in resolve(.subtitle(subtitle)) { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) } } : nil
        var x = x
        guard !badges.isEmpty else {
            if let text { draw(text.text, x: x, y: midY - text.size.height / 2, width: min(text.size.width, width), height: text.size.height) }
            return text?.size.width ?? 0
        }
        let built = badges.prefix(PanelListRules.badgeLimit(count: badges.count, width: badgeWidth, geometry: geometry)).map(badge)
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
        return (text.map { $0.size.width + Spacing.s } ?? 0)
            + PanelListRules.badgesWidth(widths, shown: widths.count, of: badges.count, overflow: overflow)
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

    /// A table's cell (`PanelCellContent`) from `x`.
    func cell(_ cell: PanelCell, x: CGFloat, midY: CGFloat, width: CGFloat) {
        let badges = cell.badges ?? []
        let value = cell.value ?? (badges.isEmpty ? cell.action.map { .text($0.title) } : nil)
        var left = x
        for part in value.map(parts) ?? [] {
            left += part.gap
            let room = max(0, min(part.size.width, x + width - left))
            draw(part.text, x: left, y: midY - part.size.height / 2, width: room, height: part.size.height)
            left += room
        }
        guard !badges.isEmpty else { return }
        if value != nil { left += Spacing.s }
        _ = subtitleLine(nil, badges, badgeWidth: width + 2 * geometry.tableCellPadding, x: left, midY: midY, width: max(0, x + width - left))
    }

    private struct Part {
        let text: GraphicsContext.ResolvedText
        let size: CGSize
        var maxWidth: CGFloat = .infinity
        /// Before it.
        var gap: CGFloat = 0
    }

    private func part(_ part: PanelResolved.Part, _ text: () -> Text) -> Part {
        let (resolved, size) = resolve(part) { text().font(.callout).foregroundStyle(.secondary) }
        return Part(text: resolved, size: size)
    }

    private func parts(of accessory: PanelAccessory) -> [Part] {
        switch accessory {
        case .text(let text):
            var part = part(.text(text)) { Text(text) }
            part.maxWidth = geometry.accessoryTextMaxWidth
            return [part]
        case .date(let iso):
            return [part(.date(iso)) { Text(PanelText.shortRelative(iso, now: now) ?? iso) }]
        case .count(let count, let symbol):
            var number = part(.count(count)) { Text("\(count)").monospacedDigit() }
            guard let symbol else { return [number] }
            number.gap = Spacing.xxs
            return [part(.symbol(symbol)) { Text(Image(systemName: symbol)) }, number]
        case .symbol(let symbol, _):
            return [part(.symbol(symbol)) { Text(Image(systemName: symbol)) }]
        case .progress, .unknown:
            return []
        }
    }
}

/// A list row's icon, text, badges and accessories, drawn (`PanelRowView.inline`, `stacked`): one drawing while its list
/// scrolls. Resized, one per part (#1676), so a step draws only those too narrow for all they hold; while a divider is
/// dragged, those only every `PanelRowPartsLayout.cutStep`.
struct PanelDrawnRow: View {
    let row: PanelRow
    let layout: PanelGeometry.RowLayout
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelRowRoom) private var room
    @Environment(\.panelNow) private var now
    @Environment(\.displayScale) private var scale
    @Environment(\.panelProbe) private var probe
    @State private var resolved = PanelResolved()

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = resolved.probe = probe
        let drawing = PanelRowDrawing(row: row, layout: layout, geometry: geometry, room: room, now: now, scale: scale)
        GeometryReader { proxy in
            let size = proxy.size
            Group {
                if let whole = resolved.whole(of: drawing) {
                    PanelRowParts(drawing: drawing, whole: whole, resolved: resolved).equatable()
                } else {
                    PanelRowPart.image(drawing, .all, size, resolved)
                }
            }
            .accessibilityRepresentation { Text(row.title) }
        }
        .frame(height: drawing.height)
    }
}

/// A row's drawings side by side. It never knows the row's width: a step of a resize only places them.
private struct PanelRowParts: View, Equatable {
    let drawing: PanelRowDrawing
    let whole: PanelRowDrawing.Whole
    let resolved: PanelResolved
    @Environment(\.panesResizing) private var resizing

    nonisolated static func == (old: Self, new: Self) -> Bool {
        old.whole == new.whole && old.drawing == new.drawing && old.resolved === new.resolved
    }

    var body: some View {
        PanelRowPartsLayout(drawing: drawing, whole: whole, resizing: resizing) {
            PanelRowPart(drawing: drawing, part: .title, resolved: resolved).equatable()
            if whole.line > 0 { PanelRowPart(drawing: drawing, part: .line, resolved: resolved).equatable().layoutValue(key: Part.self, value: .line) }
            if whole.trailing > 0 { PanelRowPart(drawing: drawing, part: .trailing, resolved: resolved).equatable().layoutValue(key: Part.self, value: .trailing) }
            if whole.rest > 0 { PanelRowPart(drawing: drawing, part: .rest, resolved: resolved).equatable().layoutValue(key: Part.self, value: .rest) }
        }
    }

    struct Part: LayoutValueKey { static let defaultValue = PanelRowDrawing.Part.title }
}

struct PanelRowPartsLayout: Layout {
    let drawing: PanelRowDrawing
    let whole: PanelRowDrawing.Whole
    let resizing: Bool

    /// What a cut part shortens by at once during a drag: its end is ragged anyway, and drawing it was most of a step.
    static let cutStep: CGFloat = 16

    /// How wide a part is drawn in the `room` it has. Each row steps at its own widths, or every one would draw in the same frame.
    static func width(whole: CGFloat, room: CGFloat, resizing: Bool, row: String) -> CGFloat {
        guard whole > room else { return whole }
        guard resizing else { return max(0, room) }
        let phase = CGFloat(row.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF } % Int(cutStep))
        return max(0, ((room - phase) / cutStep).rounded(.down) * cutStep + phase)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ends = drawing.ends(whole, width: bounds.width)
        for subview in subviews {
            let (width, trails): (CGFloat, Bool) = switch subview[PanelRowParts.Part.self] {
            case .all, .title: (Self.width(whole: whole.title, room: ends.title, resizing: resizing, row: drawing.row.id), false)
            case .line: (Self.width(whole: whole.line, room: ends.line, resizing: resizing, row: drawing.row.id), false)
            case .trailing: (whole.trailing, true)
            case .rest: (whole.rest, true)
            }
            subview.place(
                at: CGPoint(x: trails ? bounds.maxX - width : bounds.minX, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

/// One of a row's drawings: drawn again only when it or its own width changes.
private struct PanelRowPart: View, Equatable {
    let drawing: PanelRowDrawing
    let part: PanelRowDrawing.Part
    let resolved: PanelResolved

    nonisolated static func == (old: Self, new: Self) -> Bool {
        old.part == new.part && old.drawing == new.drawing && old.resolved === new.resolved
    }

    var body: some View {
        GeometryReader { Self.image(drawing, part, $0.size, resolved) }
    }

    static func image(_ drawing: PanelRowDrawing, _ part: PanelRowDrawing.Part, _ size: CGSize, _ resolved: PanelResolved) -> Image {
        Image(size: size) { context in drawing.draw(part, in: context, size: size, resolved: resolved) }
    }
}

/// What a row draws, by part. Each part is as tall as the row and draws where it stands in the whole.
struct PanelRowDrawing: Equatable {
    enum Part { case all, title, line, trailing, rest }

    /// How wide the parts are with all they hold, in whole pixels: the icon and title, the subtitle and badges, both from
    /// the row's start, the accessories beside the title and, stacked, those beside the line under it (0 = none).
    struct Whole: Equatable {
        var title: CGFloat = 0
        var line: CGFloat = 0
        var trailing: CGFloat = 0
        var rest: CGFloat = 0
    }

    let row: PanelRow
    let layout: PanelGeometry.RowLayout
    let geometry: PanelGeometry
    let room: PanelRowRoom
    let now: Date?
    let scale: CGFloat

    private var hasLine: Bool { row.subtitle?.isEmpty == false || row.badges?.isEmpty == false }
    @MainActor private var lineHeight: CGFloat {
        max(row.subtitle?.isEmpty == false ? PanelDrawn.subheadline : 0, row.badges?.isEmpty == false ? PanelDrawn.badge(geometry) : 0)
    }
    /// The accessories beside the title, and those beside the line under it.
    private var accessories: (title: [PanelAccessory], line: [PanelAccessory]) {
        guard layout == .stacked else { return (row.accessories ?? [], []) }
        let split = PanelListRules.stackedAccessories(row.accessories ?? [])
        return (split.date.map { [$0] } ?? [], split.rest)
    }
    /// What is under the title: 0 = nothing.
    @MainActor private var secondHeight: CGFloat { max(hasLine ? lineHeight : 0, accessories.line.isEmpty ? 0 : PanelDrawn.callout) }
    @MainActor private var textHeight: CGFloat { PanelDrawn.headline + (secondHeight > 0 ? Spacing.xxs + secondHeight : 0) }
    @MainActor var height: CGFloat {
        max(textHeight, row.icon == nil ? 0 : geometry.iconSlot, accessories.title.isEmpty ? 0 : PanelDrawn.callout)
    }

    /// Where the title and the line under it end in a row `width` wide.
    func ends(_ whole: Whole, width: CGFloat) -> (title: CGFloat, line: CGFloat) {
        let room = { (accessories: CGFloat) in width - (accessories > 0 ? accessories + geometry.rowSpacing : 0) }
        // Stacked, a spacer stands after the title.
        return layout == .stacked ? (room(whole.trailing) - geometry.rowSpacing, room(whole.rest)) : (room(whole.trailing), room(whole.trailing))
    }

    @MainActor func draw(_ part: Part, in context: GraphicsContext, size: CGSize, resolved: PanelResolved) {
        resolved.probe?.drawn += 1
        let pen = PanelPen(context: context, item: .row(row), geometry: geometry, now: now, resolved: resolved)
        let x = row.icon == nil ? 0 : geometry.iconSlot + geometry.rowSpacing
        let stacked = layout == .stacked
        let top = stacked ? 0 : (size.height - textHeight) / 2
        let second = top + PanelDrawn.headline + Spacing.xxs + secondHeight / 2
        let accessories = accessories
        var whole = Whole()
        if part == .all || part == .trailing,
           let start = pen.accessories(
               accessories.title, trailing: size.width, midY: stacked ? PanelDrawn.calloutMiddle : size.height / 2, spacing: geometry.rowSpacing) {
            whole.trailing = pixels(size.width - start)
        }
        if part == .all || part == .rest,
           let start = pen.accessories(accessories.line, trailing: size.width, midY: second, spacing: geometry.rowSpacing) {
            whole.rest = pixels(size.width - start)
        }
        let ends = part == .all ? self.ends(whole, width: size.width) : (title: size.width, line: size.width)
        if part == .all || part == .title {
            if let icon = row.icon {
                pen.icon(icon, in: CGRect(
                    x: 0, y: stacked ? 0 : (size.height - geometry.iconSlot) / 2, width: geometry.iconSlot, height: geometry.iconSlot))
            }
            pen.title(row.title, in: CGRect(x: x, y: top, width: max(0, ends.title - x), height: PanelDrawn.headline))
        }
        if hasLine, part == .all || part == .line {
            whole.line = pixels(x + pen.subtitleLine(
                row.subtitle, row.badges ?? [], badgeWidth: room.badgeWidth, x: x, midY: second, width: max(0, ends.line - x)))
        }
        guard part == .all else { return }
        resolved.drew(self) {
            whole.title = pixels(x + pen.wholeWidth(ofTitle: row.title))
            return whole
        }
    }

    private func pixels(_ width: CGFloat) -> CGFloat { (width * scale).rounded(.up) / scale }
}

/// A table row's icon, title and subtitle on one line, drawn (`PanelTableRowView.titleViews`). Resized, it draws again only where it
/// is too narrow for all it holds, as `PanelDrawnRow`.
struct PanelDrawnTableTitle: View {
    let row: PanelRow
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelNow) private var now
    @Environment(\.panelProbe) private var probe
    @Environment(\.panesResizing) private var resizing
    @State private var resolved = PanelResolved()

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = resolved.probe = probe
        GeometryReader { proxy in
            let room = proxy.size.width
            let width = resolved.titleWidth(of: row).map { PanelRowPartsLayout.width(whole: $0, room: room, resizing: resizing, row: row.id) } ?? room
            PanelTableTitleDrawing(row: row, geometry: geometry, now: now, resolved: resolved).equatable()
                .frame(width: width)
                .accessibilityRepresentation { Text(row.title) }
        }
        .frame(height: PanelDrawn.tableRow(geometry))
    }
}

private struct PanelTableTitleDrawing: View, Equatable {
    let row: PanelRow
    let geometry: PanelGeometry
    let now: Date?
    let resolved: PanelResolved

    nonisolated static func == (old: Self, new: Self) -> Bool {
        old.row == new.row && old.geometry == new.geometry && old.now == new.now && old.resolved === new.resolved
    }

    var body: some View {
        GeometryReader { proxy in
            Image(size: proxy.size) { context in draw(context, proxy.size) }
        }
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        resolved.probe?.drawn += 1
        let pen = PanelPen(context: context, item: .row(row), geometry: geometry, now: now, resolved: resolved)
        var x: CGFloat = 0
        if let icon = row.icon {
            pen.icon(icon, in: CGRect(x: 0, y: (size.height - geometry.iconSlot) / 2, width: geometry.iconSlot, height: geometry.iconSlot))
            x = geometry.iconSlot + geometry.rowSpacing
        }
        let whole = pen.wholeWidth(ofTitle: row.title), title = min(whole, max(0, size.width - x))
        pen.title(row.title, in: CGRect(x: x, y: (size.height - PanelDrawn.headline) / 2, width: title, height: PanelDrawn.headline))
        var width = x + whole
        if let subtitle = row.subtitle, !subtitle.isEmpty {
            let own = pen.wholeWidth(ofSubtitle: subtitle), start = x + title + Spacing.s
            width += Spacing.s + own
            if start < size.width {
                pen.subtitle(subtitle, in: CGRect(
                    x: start, y: (size.height - PanelDrawn.subheadline) / 2, width: min(own, size.width - start), height: PanelDrawn.subheadline))
            }
        }
        resolved.drew(titleOf: row, width: (width * context.environment.displayScale).rounded(.up) / context.environment.displayScale)
    }
}

/// A table row's cells without an action, drawn at their columns.
struct PanelDrawnCells: View {
    let row: PanelRow
    let columns: [PanelTableLayout.Column]
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelNow) private var now
    @Environment(\.panelProbe) private var probe
    @State private var resolved = PanelResolved()

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = resolved.probe = probe
        PanelDrawing(height: PanelDrawn.tableRow(geometry)) { [row, columns, geometry, now, resolved] context, size in
            resolved.probe?.drawn += 1
            let pen = PanelPen(context: context, item: .row(row), geometry: geometry, now: now, resolved: resolved)
            for column in columns {
                guard let cell = row.cells?[column.id], cell.action == nil || row.disabled == true || cell.action?.disabled == true else { continue }
                pen.cell(
                    cell, x: column.x + geometry.tableCellPadding, midY: size.height / 2, width: column.width - 2 * geometry.tableCellPadding)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A grid tile's content, drawn.
struct PanelDrawnTile: View {
    let tile: PanelTile
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelNow) private var now
    @Environment(\.panelProbe) private var probe
    @State private var resolved = PanelResolved()

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = resolved.probe = probe
        let top = max(geometry.iconSlot, PanelDrawn.badge(geometry))
        PanelDrawing(height: top + 2 * Spacing.s + 2 * PanelDrawn.headline + PanelDrawn.subheadline, title: tile.title) { [tile, geometry, now, resolved] context, size in
            let pen = PanelPen(context: context, item: .tile(tile), geometry: geometry, now: now, resolved: resolved)
            if let icon = tile.icon { pen.icon(icon, in: CGRect(x: 0, y: 0, width: geometry.iconSlot, height: geometry.iconSlot)) }
            let start = tile.icon == nil ? 0 : geometry.iconSlot + Spacing.s
            pen.badges(tile.badges ?? [], from: start + Spacing.s, to: size.width, midY: PanelDrawn.badge(geometry) / 2, trailing: true)
            pen.title(tile.title, in: CGRect(x: 0, y: top + Spacing.s, width: size.width, height: 2 * PanelDrawn.headline))
            if let subtitle = tile.subtitle {
                pen.subtitle(subtitle, in: CGRect(x: 0, y: size.height - PanelDrawn.subheadline, width: size.width, height: PanelDrawn.subheadline))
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
    @Environment(\.panelProbe) private var probe
    @State private var resolved = PanelResolved()

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = resolved.probe = probe
        let badges = card.badges ?? [], accessories = card.accessories ?? []
        let subtitle = card.subtitle == nil ? 0 : Spacing.xs + PanelDrawn.subheadline
        let bottom = max(badges.isEmpty ? 0 : PanelDrawn.badge(geometry), accessories.isEmpty ? 0 : PanelDrawn.callout)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                if let icon = card.icon { PanelIconView(icon: icon) }
                Text(card.title).font(.headline).lineLimit(3)
                Spacer(minLength: 0)
            }
            PanelDrawing(height: subtitle + (bottom > 0 ? Spacing.xs + bottom : 0)) { [card, geometry, now, resolved] context, size in
                let pen = PanelPen(context: context, item: .tile(card), geometry: geometry, now: now, resolved: resolved)
                if let subtitle = card.subtitle {
                    pen.subtitle(subtitle, in: CGRect(x: 0, y: Spacing.xs, width: size.width, height: PanelDrawn.subheadline))
                }
                let end = pen.accessories(accessories, trailing: size.width, midY: size.height - bottom / 2, spacing: Spacing.s)
                pen.badges(
                    badges, from: 0, to: end.map { $0 - 2 * Spacing.s } ?? size.width - Spacing.s, midY: size.height - bottom / 2, trailing: false)
            }
        }
    }
}
#endif
