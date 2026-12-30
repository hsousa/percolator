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
    /// The pane's width.
    let width: CGFloat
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

    private var splits: Bool { placement == .split && (shown != nil || placeholder != nil) }

    var body: some View {
        // Each part takes the pane's width whatever its own: `width` is measured on this view, so a part sized by the last
        // one would hold a pane that shrinks at its old width.
        ZStack {
            HStack(spacing: 0) {
                content
                    .frame(width: splits ? geometry.splitListWidth(in: width) : nil)
                    .frame(maxWidth: splits ? nil : .infinity, maxHeight: .infinity)
                    // Covered: VoiceOver reads the detail only.
                    .accessibilityHidden(placement == .covering && shown != nil)
                if splits {
                    Rectangle().fill(.separator).frame(width: 1).accessibilityHidden(true)
                    side.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if placement.floats, let shown { card(shown).frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing) }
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
            .frame(width: placement == .covering ? max(0, width - 2 * inset) : geometry.trailingDetailWidth(in: width))
            .frame(maxHeight: .infinity)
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
