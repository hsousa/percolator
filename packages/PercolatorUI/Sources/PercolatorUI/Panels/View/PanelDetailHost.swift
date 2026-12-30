import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A list or board and its selected row's or card's detail (spec "Detail"), placed by `PanelDetailPlacement`: beside a wide
/// list, in a card floating over the content, or in a sheet. The content keeps its identity throughout, so it stays
/// scrolled where it was. Close, Esc and a click on the content's empty space close it (`PanelActionRunner.closeDetail`).
struct PanelDetailHost<Content: View>: View {
    let placement: PanelDetailPlacement
    /// The row or card whose detail shows; nil = the content alone.
    let shown: PanelShownItem?
    let runner: PanelActionRunner
    /// How deep a list's rows nest (`PanelRowRoom`).
    var rowDepth = 0
    /// The words beside a list that keeps room for a detail (`PanelListRules.keepsDetailRoom`) while none shows.
    var placeholder: String?
    /// A wide board's: whether the card covers it.
    var expanded: Binding<Bool>?
    /// Clears the selection.
    let dismiss: () -> Void
    /// The first action of the item with this id: a double-click whose second click lands on the card it opened.
    let runPrimary: (String) -> Void
    @ViewBuilder let content: Content
    @Environment(\.panelGeometry) private var geometry
    /// The content's. Never the width itself (#1676): widths come from the layouts below, so a step of a resize is one
    /// layout pass, not a state change and another pass.
    @State private var room: PanelRowRoom?

    private var splits: Bool { placement == .split && (shown != nil || placeholder != nil) }

    var body: some View {
        ZStack {
            PanelSplitLayout(geometry: geometry) {
                content
                    .environment(\.panelRowRoom, room ?? PanelRowRoom(width: 0, deepest: rowDepth, geometry: geometry))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: PanelRowRoom.self) { [rowDepth, geometry] in
                        PanelRowRoom(width: $0.size.width, deepest: rowDepth, geometry: geometry)
                    } action: { room = $0 }
                    // Covered: VoiceOver reads the detail only.
                    .accessibilityHidden(placement == .covering && shown != nil)
                if splits {
                    Rectangle().fill(.separator).accessibilityHidden(true)
                    ZStack { side }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            PanelFloatingLayout(covers: placement == .covering, geometry: geometry) {
                if placement.floats, let shown { card(shown) }
            }
        }
        .onKeyPress(.escape) {
            guard let shown, runner.model.escapeClosesDetail(of: shown.id) else { return .ignored }
            runner.closeDetail(shown.id, dismiss: dismiss)
            return .handled
        }
        .sheet(
            item: Binding(get: { placement == .sheet ? shown : nil }, set: { if $0 == nil { dismiss() } }),
            onDismiss: { runner.detailSheetClosed() },
            content: { PanelDetailSheet(id: $0.id, runner: runner, dismiss: dismiss) })
    }

    @ViewBuilder private var side: some View {
        if let shown {
            detail(shown)
        } else if let placeholder {
            Text(placeholder)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(geometry.detailPadding)
                .accessibilityIdentifier(PanelIDs.detailPlaceholder)
        }
    }

    private func detail(_ shown: PanelShownItem) -> some View {
        PanelItemDetail(id: shown.id, runner: runner, controls: PanelDetailControls(expanded: expanded) {
            runner.closeDetail(shown.id, dismiss: dismiss)
        })
        .id(shown.id)
    }

    private func card(_ shown: PanelShownItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: geometry.floatingDetailRadius, style: .continuous)
        let inset = geometry.floatingDetailInset
        return detail(shown)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Clicks between its controls never reach the content behind.
            .background { Color.clear.contentShape(.rect).onTapGesture {} }
            .clipShape(shape)
            // The composer's and the palette's glass, under most of the pane's background: a selected row behind would tint it.
            .background(.background.opacity(0.8), in: shape)
            .glassEffect(.regular, in: shape)
            #if os(macOS)
            .background { PanelSecondClick { runPrimary(shown.id) }.frame(width: 0, height: 0).id(shown.id) }
            #endif
            .padding(inset)
            .transition(.move(edge: .trailing).combined(with: .opacity))
            // Without it the leaving card drops behind the content, and seems to vanish.
            .zIndex(1)
    }
}

/// The content, alone or beside a separator and the detail's side. It takes the pane's size whatever its parts': a part laid
/// out for the last width never holds a pane that shrinks.
private struct PanelSplitLayout: Layout {
    let geometry: PanelGeometry

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let separator: CGFloat = 1
        let content = subviews.count > 1 ? geometry.splitListWidth(in: bounds.width) : bounds.width
        let widths = [content, separator, max(0, bounds.width - content - separator)]
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }
}

/// The floating card, inset included, over the pane's trailing side or all of it.
private struct PanelFloatingLayout: Layout {
    let covers: Bool
    let geometry: PanelGeometry

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = covers ? bounds.width : geometry.trailingDetailWidth(in: bounds.width) + 2 * geometry.floatingDetailInset
        for subview in subviews {
            subview.place(
                at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing,
                proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

/// The row or card whose detail shows.
struct PanelShownItem: Equatable, Identifiable {
    let id: String
}

/// The window controls at the end of a detail's bar.
struct PanelDetailControls {
    /// A card that can cover its board, or trail it again; nil = no such button.
    var expanded: Binding<Bool>?
    let close: () -> Void
}

/// A row's or card's detail as the model has it (`PanelTabModel.shownDetail`): the program's node, a spinner, or why it
/// didn't load with Retry. Hosts give it the id as identity: the next item's never opens scrolled or focused as the last.
struct PanelItemDetail: View {
    let id: String
    let runner: PanelActionRunner
    /// nil = the sheet's toolbar has them, and the actions.
    let controls: PanelDetailControls?

    var body: some View {
        if case .node(let node)? = runner.model.shownDetail(of: id) {
            PanelDetailNode(node: node, owner: id, runner: runner, controls: controls, showsBar: controls != nil)
        } else {
            VStack(spacing: 0) {
                if let controls { PanelDetailBarRow(controls: controls) }
                unloaded.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder private var unloaded: some View {
        switch runner.model.shownDetail(of: id) {
        case .failed(let message)?:
            PanelErrorContent(title: String(localized: "Couldn't load the detail", bundle: #bundle), message: message) {
                runner.model.retryDetail(row: id)
            }
        default:
            PanelLoadingContent()
        }
    }
}

/// A detail in a sheet (iPhone, a narrow iPad pane): its actions and Close are the sheet's toolbar. The panel's dialogs and
/// refusals show here while it is up: the system presents nothing from the view under a sheet.
struct PanelDetailSheet: View {
    let id: String
    let runner: PanelActionRunner
    let dismiss: () -> Void
    @State private var width: CGFloat = 0

    private var actions: [PanelAction] {
        if case .node(.detail(let detail))? = runner.model.shownDetail(of: id) { detail.actions ?? [] } else { [] }
    }

    var body: some View {
        let actions = actions
        let layout = PanelDetailBar.layout(actions, width: width)
        let closing = runner.model.detailClosing(of: id)
        NavigationStack {
            VStack(spacing: 0) {
                NoticeStack(PanelNotices.refusals(of: runner.model))
                PanelItemDetail(id: id, runner: runner, controls: nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { runner.closeDetail(id, dismiss: dismiss) } label: { Image(systemName: "xmark") }
                        .keyboardShortcut(.cancelAction)
                        .disabled(closing == .waits)
                        .help(PanelText.closeDetail)
                        .accessibilityLabel(PanelText.closeDetail)
                        .accessibilityIdentifier(PanelIDs.closeDetail)
                }
                if !layout.icons.isEmpty || !layout.menu.isEmpty {
                    ToolbarItemGroup(placement: .primaryAction) {
                        ForEach(layout.icons, id: \.self) { index in
                            PanelDetailActionButton(action: actions[index], index: index, owner: id, runner: runner, iconOnly: true)
                        }
                        if !layout.menu.isEmpty {
                            PanelDetailActionMenu(actions: actions, indices: layout.menu, owner: id, runner: runner)
                        }
                    }
                }
                if let titled = layout.titled {
                    ToolbarItem(placement: .confirmationAction) {
                        PanelDetailActionButton(action: actions[titled], index: titled, owner: id, runner: runner)
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .presentationDetents([.medium, .large])
        .modifier(PanelSheetSwipe(refused: closing != .now) { runner.closeDetail(id, dismiss: dismiss) })
        .modifier(PanelDialogs(runner: runner, inDetailSheet: true))
        .onAppear { runner.detailSheetOpened(close: dismiss) }
    }
}
