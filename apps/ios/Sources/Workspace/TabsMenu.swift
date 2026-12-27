import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A pane's title (#1262): a menu naming the tab the pane shows (icon, name, chevron; a dot on the chevron while a revealed
/// tab is unseen), the session under it. Trimmed in #1284: the open tabs in one flat list, no area names (tap shows one
/// in this pane; #1263: in a split, the other half's tab swaps over), New Tab ▸, then Full Screen (#1266: only for a
/// simulator or browser tab), Swap Sides and Show Alone (a split, both halves), then Close Tab last. ◫ is the only way
/// into a split. In a split each half has one (`workspace.tabs` left, `workspace.tabs.right`). Rules: PercolatorUI
/// `WorkspacePresentation`.
struct TabsMenu: View {
    let presentation: WorkspacePresentation
    /// The half it titles; nil = the one pane.
    let pane: SplitSide?
    let subtitle: String?
    let actions: WorkspaceActions
    let confirmClose: (Surface) -> Void
    /// Show Alone: the split hides keeping that half's tab.
    let closeSplit: (SplitSide) -> Void
    /// Full Screen (#1266): the pane's simulator or browser tab as a cover.
    let enterFullScreen: (Surface) -> Void
    /// The one pane's bar centre in window points (#1284); nil in a split's half (always leading).
    var barMidX: Double?
    /// The shown tab loads (#1539): the title's icon spins.
    let isLoading: (Surface) -> Bool
    @Environment(\.agentPages) private var agentPages
    /// A split half's room (`SplitTitleBar`): the label truncates within it rather than run into the other half.
    @Environment(\.paneTitleMaxWidth) private var maxWidth

    var body: some View {
        let row = presentation.titleRow(for: pane)
        let isLoading = row.map { self.isLoading($0.surface) } ?? false
        Menu {
            // Items carry no ids: a system menu drops them (UI tests find them by title).
            Section {
                ForEach(presentation.rows) { row in
                    Button { actions.show(row.surface, in: pane) } label: {
                        Label {
                            // On the text: a system menu drops a label set on the button.
                            Text(verbatim: row.title)
                                .accessibilityLabel(Text(verbatim: row.menuAccessibilityLabel ?? row.title))
                        } icon: {
                            if let icon = row.menuProgramIcon {
                                ProgramIconImage(icon: icon, size: 22)
                            } else {
                                Image(systemName: row.menuSymbol)
                            }
                        }
                        if let detail = row.detail { Text(verbatim: detail) }
                    }
                }
            }
            Section { NewTabMenu(kinds: presentation.newTabKinds, actions: actions) }
            Section {
                if let fullScreen = presentation.fullScreenSurface(for: pane) {
                    Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { enterFullScreen(fullScreen) }
                }
                if presentation.split != nil, let pane {
                    Button("Swap Sides", systemImage: "arrow.left.arrow.right") {
                        actions.setSplit(presentation.splitSwapped())
                    }
                    Button("Show Alone", systemImage: "rectangle") { closeSplit(pane) }
                }
            }
            if let row = presentation.closableRow(for: pane) {
                Section {
                    if case .agent(let agent) = row.surface, let agentPages {
                        Button("Rename Agent…", systemImage: "pencil") { agentPages.rename(agent) }
                    }
                    Button(Self.closeTitle(row.surface), systemImage: "xmark", role: .destructive) {
                        confirmClose(row.surface)
                    }
                }
            }
        } label: {
            TitleLabel(
                row: row, isLoading: isLoading, subtitle: subtitle ?? "",
                hasUnseen: presentation.hasUnseen && pane != .right, leading: pane != nil, barMidX: barMidX,
                maxWidth: maxWidth)
        }
        .menuOrder(.fixed)
        .accessibilityLabel(TabLoadingText.spoken(presentation.titleAccessibilityLabel(for: pane), isLoading: isLoading))
        .accessibilityIdentifier(pane == .right ? "workspace.tabs.right" : "workspace.tabs")
    }

    static func closeTitle(_ surface: Surface) -> LocalizedStringKey {
        switch surface {
        case .terminal: "Close Terminal"
        case .agent: "Close Agent"
        default: "Close Tab"
        }
    }
}

/// New Tab (#1428): the palette's Open…, everything the session can open, panels too, with where it goes. Without a
/// palette to show (#1284's menu): the kinds the session can open (an open Diff or Files is hidden), each where
/// `SessionLayout.openingRegion` puts it (`WorkspaceActions.open`). Also the empty state's.
struct NewTabMenu: View {
    let kinds: [NewTabKind]
    let actions: WorkspaceActions
    @Environment(\.openTabPalette) private var openTabPalette

    var body: some View {
        if let openTabPalette {
            Button("New Tab", systemImage: "plus") { openTabPalette() }
        } else {
            Menu("New Tab", systemImage: "plus") {
                ForEach(kinds) { kind in
                    Button(kind.title, systemImage: kind.symbol) { Task { await actions.open(kind) } }
                }
            }
        }
    }
}

/// The palette pages about the shown session's agents (#1454): New Agent's composer, Rename Agent.
struct AgentPages {
    let new: @MainActor () -> Void
    let rename: @MainActor (AgentID) -> Void
}

extension EnvironmentValues {
    @Entry var agentPages: AgentPages?
}

/// The pane's icon and name with a chevron (its dot = an unseen reveal), the session under them; 44 pt tall. Centred
/// for the one pane while the bar centres it, leading in a split's half (`leading`) or once the system pushed the one
/// pane's menu leading (#1284: a folded Duo's simulator controls; `WorkspaceSplitGeometry.titleIsCentered`), never
/// wider than `maxWidth` (each line truncates). The alignment never changes the label's width: no layout loop.
private struct TitleLabel: View {
    let row: WorkspacePresentation.Row?
    let isLoading: Bool
    let subtitle: String
    let hasUnseen: Bool
    let leading: Bool
    let barMidX: Double?
    let maxWidth: Double?
    @State private var midX: Double?

    private var alignsLeading: Bool {
        guard !leading, let barMidX, let midX else { return leading }
        return !WorkspaceSplitGeometry.titleIsCentered(midX: midX, barMidX: barMidX)
    }

    var body: some View {
        CappedWidth(cap: maxWidth) { label }
            .onGeometryChange(for: Double.self) { $0.frame(in: .global).midX } action: { midX = $0 }
    }

    /// An agent's provider's mark (its state follows the title, #1621), as its tab shows on the Mac; a terminal's program
    /// (#1394), any other tab its symbol.
    @ViewBuilder private func icon(of row: WorkspacePresentation.Row) -> some View {
        if let icon = row.programIcon {
            ProgramIconView(icon: icon, size: 16)
        } else if let icon = row.providerIcon {
            ProviderMark(icon: icon, tinted: true)
        } else {
            Image(systemName: row.symbol).imageScale(.small)
        }
    }

    private var label: some View {
        VStack(alignment: alignsLeading ? .leading : .center, spacing: 0) {
            HStack(spacing: Spacing.s) {
                if let row {
                    TabLoadingIcon(isLoading: isLoading, color: .primary) { icon(of: row) }
                    Text(verbatim: row.title).lineLimit(1)
                    if let state = row.state { StatusGlyph(state) }
                } else {
                    Text("Tabs")
                }
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .overlay(alignment: .topTrailing) {
                        if hasUnseen {
                            Circle().fill(Color.accentColor).frame(width: 8, height: 8).offset(x: 5, y: -4)
                        }
                    }
            }
            .font(.headline)
            if !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.primary)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Proposes at most `cap` points of width to its content, whatever it is offered (a toolbar menu sizes its label at the
/// ideal width, where a frame's maximum wouldn't truncate the text).
private struct CappedWidth: Layout {
    let cap: Double?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(capped(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: capped(proposal))
    }

    private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        guard let cap else { return proposal }
        return ProposedViewSize(width: max(0, min(proposal.width ?? cap, cap)), height: proposal.height)
    }
}

extension EnvironmentValues {
    /// The width a split half's title menu may take (`SplitTitleBar`); nil = the one pane's, unbounded.
    @Entry var paneTitleMaxWidth: Double?
}
