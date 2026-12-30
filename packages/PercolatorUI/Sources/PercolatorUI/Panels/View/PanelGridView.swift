import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel grid (spec "Grid"): tiles in an adaptive grid. A click selects, a double-click or ↵ runs the tile's first
/// action, arrows move the selection, every action is in the context menu.
struct PanelGridView: View {
    let grid: PanelGrid
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry
    @State private var width: CGFloat = 0
    /// A click on a tile or card takes keyboard focus, so arrows and ↵ act on what it selected.
    @FocusState private var focused: Bool
    @Environment(\.surfaceFocusRequest) private var focusRequest

    private var model: PanelTabModel { runner.model }

    var body: some View {
        let spacing = geometry.gridSpacing
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: geometry.gridTileMinWidth), spacing: geometry.gridSpacing)],
                      spacing: geometry.gridSpacing) {
                ForEach(grid.tiles) { tile in
                    PanelTileView(tile: tile, style: .tile, selected: model.selection.contains(tile.id), runner: runner)
                }
            }
            .padding(geometry.gridSpacing)
            .onGeometryChange(for: CGFloat.self) { $0.size.width - 2 * spacing } action: { width = $0 }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .simultaneousGesture(TapGesture().onEnded { focused = true })
        .onChange(of: focusRequest) { focused = true }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
            guard let arrow = PanelArrow(press.key),
                  let next = PanelGridRules.next(from: model.selection.first, arrow, in: grid.tiles,
                                                 columns: PanelGridRules.columns(width: width, geometry: geometry))
            else { return .ignored }
            model.select([next])
            return .handled
        }
        .onKeyPress(.return) {
            guard model.selection.count == 1, let tile = grid.tiles.first(where: { model.selection.contains($0.id) }),
                  let (action, index) = PanelBoardRules.primaryAction(of: tile) else { return .ignored }
            runner.perform(action, id: PanelIDs.action(tile.id, index), rows: [tile.id])
            return .handled
        }
    }
}

extension PanelArrow {
    init?(_ key: KeyEquivalent) {
        switch key {
        case .upArrow: self = .up
        case .downArrow: self = .down
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        default: return nil
        }
    }
}

/// A grid tile or a board card (spec "Grid", "Board"): one accessibility element, click selects, double-click runs the
/// first action (touch: a tap runs it or shows a card's detail, `PanelBoardRules.tap`), context menu holds every action
/// (and a card's "Move to…").
struct PanelTileView: View {
    enum Style { case tile, card }

    let tile: PanelTile
    let style: Style
    let selected: Bool
    let runner: PanelActionRunner
    /// A click or tap selected it, also when it already was.
    var onSelect: () -> Void = {}
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelProbe) private var probe
    @State private var hovering = false
    #if os(macOS)
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.panelDraws) private var drawing

    /// At rest, its content in one drawing (`PanelDrawn`).
    private var draws: Bool {
        drawing && !touch && layoutDirection == .leftToRight && !isBusy && failure == nil
            && (style == .tile ? PanelDrawn.draws(tile: tile) : PanelDrawn.draws(card: tile))
    }
    #endif

    private var model: PanelTabModel { runner.model }
    private var disabled: Bool { tile.disabled == true }
    private var radius: CGFloat { style == .tile ? geometry.tileCornerRadius : geometry.cardCornerRadius }
    private var touch: Bool { geometry.rowActions == .swipe }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = probe?.bodies += 1
        content
            .padding(style == .tile ? geometry.gridSpacing : geometry.cardPadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(hovering && !disabled ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.quaternary)))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .opacity(disabled ? 0.5 : 1)
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onHover { hovering = $0 }
            // Touch has no double-click: a tap acts at once (`PanelBoardRules.tap`); a double-tap gesture would
            // only delay it.
            .gesture(TapGesture(count: 2).onEnded { runPrimary() }, isEnabled: !touch)
            .onTapGesture { touch ? touchTap() : click() }
            .contextMenu { menu }
            .help(tile.title)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(PanelBoardRules.label(tile, now: .now))
            .accessibilityValue(selected ? String(localized: "Selected", bundle: #bundle) : "")
            .accessibilityIdentifier(style == .tile ? PanelIDs.tile(tile.id) : PanelIDs.card(tile.id))
            .accessibilityActions {
                ForEach(Array((disabled ? [] : tile.actions ?? []).enumerated()), id: \.offset) { index, action in
                    Button(action.title) { runner.perform(action, id: PanelIDs.action(tile.id, index), rows: [tile.id]) }
                }
                if style == .card {
                    ForEach(model.moveTargets(of: tile.id)) { column in
                        Button(String(localized: "Move to \(column.title)", bundle: #bundle)) { model.moveCard(tile.id, to: column.id) }
                    }
                }
            }
    }

    private var isBusy: Bool {
        model.isMoving(card: tile.id) || (tile.actions ?? []).indices.contains { model.isBusy(PanelIDs.action(tile.id, $0)) }
    }

    private var failure: String? { PanelActMarks.failure(of: tile.id, actions: tile.actions?.count ?? 0, in: model) }

    @ViewBuilder private var content: some View {
        #if os(macOS)
        if draws {
            switch style {
            case .tile: PanelDrawnTile(tile: tile)
            case .card: PanelDrawnCard(card: tile)
            }
        } else {
            views
        }
        #else
        views
        #endif
    }

    @ViewBuilder private var views: some View {
        switch style {
        case .tile:
            // Every line keeps its space when empty (no icon or badges, a short title, no subtitle), so all tiles of a
            // grid are one height at a given text size.
            VStack(alignment: .leading, spacing: Spacing.s) {
                ZStack(alignment: .topLeading) {
                    tileLineHeight
                    HStack(alignment: .top, spacing: Spacing.s) {
                        if let icon = tile.icon { PanelIconView(icon: icon).font(.title2) }
                        Spacer(minLength: 0)
                        if let badges = tile.badges, !badges.isEmpty { PanelBadges(badges: badges) }
                        busy
                    }
                }
                title
                Text(tile.subtitle ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1, reservesSpace: true)
                    .accessibilityHidden(tile.subtitle == nil)
            }
        case .card:
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    if let icon = tile.icon { PanelIconView(icon: icon) }
                    Text(tile.title).font(.headline).lineLimit(3)
                    Spacer(minLength: 0)
                    busy
                }
                if let subtitle = tile.subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                if !(tile.badges ?? []).isEmpty || !(tile.accessories ?? []).isEmpty {
                    HStack(spacing: Spacing.s) {
                        if let badges = tile.badges, !badges.isEmpty { PanelBadges(badges: badges) }
                        Spacer(minLength: 0)
                        ForEach(Array((tile.accessories ?? []).enumerated()), id: \.offset) { _, accessory in
                            PanelAccessoryView(accessory: accessory)
                        }
                    }
                }
            }
        }
    }

    /// At least two lines tall whatever it says: the space reserved for a missing line falls short of one by part of a point.
    @ViewBuilder private var title: some View {
        let title = Text(tile.title).font(.headline).lineLimit(2, reservesSpace: true)
        #if os(macOS)
        title.frame(minHeight: 2 * PanelDrawn.headline, alignment: .topLeading)
        #else
        title
        #endif
    }

    /// The height of a tile's icon and badge line, kept without either: an icon slot and a badge, both invisible.
    private var tileLineHeight: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 0, height: geometry.iconSlot)
            PanelBadgeView(overflow: 1, help: "").hidden().frame(width: 0)
        }
        .accessibilityHidden(true)
    }

    /// A running action or move: a small progress view (spec "Busy"); else a failed one's mark (#1424).
    @ViewBuilder private var busy: some View {
        if isBusy {
            ProgressView().controlSize(.mini)
        } else if let failure {
            PanelActFailureMark().imageScale(.small).help(PanelText.actFailed(tile.title, failure))
        }
    }

    @ViewBuilder private var menu: some View {
        if !disabled {
            ForEach(Array((tile.actions ?? []).enumerated()), id: \.offset) { index, action in
                Button(role: action.style == .destructive ? .destructive : nil) {
                    runner.perform(action, id: PanelIDs.action(tile.id, index), rows: [tile.id])
                } label: {
                    if let symbol = action.symbol { Label(action.title, systemImage: symbol) } else { Text(action.title) }
                }
                .disabled(action.disabled == true || model.isBusy(PanelIDs.action(tile.id, index)))
            }
            if style == .card {
                let targets = model.moveTargets(of: tile.id)
                if !targets.isEmpty {
                    Menu(String(localized: "Move to…", bundle: #bundle)) {
                        ForEach(targets) { column in
                            Button(column.title) { model.moveCard(tile.id, to: column.id) }
                        }
                    }
                }
            }
        }
    }

    private func click() {
        if !disabled { select() }
    }

    private func select() {
        onSelect()
        model.select([tile.id])
    }

    private func touchTap() {
        switch PanelBoardRules.tap(on: tile, isCard: style == .card) {
        case .run(let index):
            guard let action = tile.actions?[index] else { return }
            runner.perform(action, id: PanelIDs.action(tile.id, index), rows: [tile.id])
        case .select: select()
        case .none: break
        }
    }

    private func runPrimary() {
        guard let (action, index) = PanelBoardRules.primaryAction(of: tile) else { return }
        select()
        runner.perform(action, id: PanelIDs.action(tile.id, index), rows: [tile.id])
    }
}
