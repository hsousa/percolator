import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A pane's title (#1262): a menu naming the tab the pane shows (icon, name, chevron; a dot on the chevron while a revealed
/// tab is unseen), the session under it. It lists the open tabs by area (Main, Side, Bottom): tap shows one in this pane
/// (#1263: in a split, the other half's tab swaps over). Then the pane's Move ▸ and Close (a system menu row has no
/// long-press of its own: a nested menu's `primaryAction` is ignored, its tap opens the submenu), then the split's
/// commands (Swap Sides, Show Alone, Close Split) or Split With ▸, Full Screen (#1266: a simulator or browser tab), and
/// New Tab…. In a split each half has
/// one (`workspace.tabs` left, `workspace.tabs.right`). Rules: PercolatorUI `WorkspacePresentation`.
struct TabsMenu: View {
    let presentation: WorkspacePresentation
    /// The half it titles; nil = the one pane.
    let pane: SplitSide?
    let subtitle: String?
    let actions: WorkspaceActions
    let newTab: () -> Void
    let confirmClose: (Surface) -> Void
    /// Show Alone / Close Split: the split hides keeping that half's tab.
    let closeSplit: (SplitSide) -> Void
    /// Full Screen (#1266): the pane's simulator or browser tab as a cover.
    let enterFullScreen: (Surface) -> Void
    /// A split half's room (`SplitTitleBar`): the label truncates within it rather than run into the other half.
    @Environment(\.paneTitleMaxWidth) private var maxWidth

    var body: some View {
        Menu {
            ForEach(presentation.sections) { section in
                Section(Self.title(section.region)) {
                    ForEach(section.rows) { row in
                        Button { actions.show(row.surface, in: pane) } label: {
                            Label(row.title, systemImage: row.menuSymbol)
                            if let detail = row.detail { Text(verbatim: detail) }
                        }
                    }
                }
            }
            // Items carry no ids: a system menu drops them (UI tests find them by title).
            if let row = presentation.titleRow(for: pane) {
                PaneActions(row: row, presentation: presentation, actions: actions, confirmClose: confirmClose)
            }
            Section {
                if presentation.split != nil, let pane {
                    Button("Swap Sides", systemImage: "arrow.left.arrow.right") {
                        actions.setSplit(presentation.splitSwapped())
                    }
                    // The left half's Show Alone would be Close Split.
                    if pane == .right {
                        Button("Show Alone", systemImage: "rectangle") { closeSplit(pane) }
                    }
                    Button("Close Split", systemImage: "xmark.rectangle") { closeSplit(.left) }
                } else if presentation.canSplit {
                    // An empty submenu isn't drawn: shown only with a tab to pair (`canSplit`).
                    Menu("Split With", systemImage: "rectangle.split.2x1") {
                        ForEach(presentation.splitCandidates) { row in
                            Button(row.title, systemImage: row.symbol) {
                                actions.setSplit(presentation.splitStarting(with: row.surface))
                            }
                        }
                    }
                }
                // Listed for every pane, enabled for a simulator or a browser tab (#1266).
                let fullScreen = presentation.fullScreenSurface(for: pane)
                Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                    if let fullScreen { enterFullScreen(fullScreen) }
                }
                .disabled(fullScreen == nil)
                Button("New Tab…", systemImage: "plus", action: newTab)
            }
        } label: {
            TitleLabel(
                row: presentation.titleRow(for: pane), subtitle: subtitle ?? "",
                hasUnseen: presentation.hasUnseen && pane != .right, leading: pane != nil, maxWidth: maxWidth)
        }
        .menuOrder(.fixed)
        .accessibilityLabel(presentation.titleAccessibilityLabel(for: pane))
        .accessibilityIdentifier(pane == .right ? "workspace.tabs.right" : "workspace.tabs")
    }

    static func title(_ region: LayoutRegion) -> LocalizedStringKey {
        switch region {
        case .main: "Main"
        case .side: "Side"
        case .bottom: "Bottom"
        }
    }
}

/// The pane's icon and name with a chevron (its dot = an unseen reveal), the session under them; 44 pt tall. Centred
/// for the one pane, leading in a split's half (`leading`), never wider than `maxWidth` (each line truncates).
private struct TitleLabel: View {
    let row: WorkspacePresentation.Row?
    let subtitle: String
    let hasUnseen: Bool
    let leading: Bool
    let maxWidth: Double?

    var body: some View {
        CappedWidth(cap: maxWidth) { label }
    }

    private var label: some View {
        VStack(alignment: leading ? .leading : .center, spacing: 0) {
            HStack(spacing: Spacing.s) {
                if let row {
                    Image(systemName: row.symbol).imageScale(.small)
                    Text(verbatim: row.title).lineLimit(1)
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

/// The shown pane's tab: Move ▸ (up, down, to another area) and Close (`Session.canClose`, `TabCloseConfirmation`).
private struct PaneActions: View {
    let row: WorkspacePresentation.Row
    let presentation: WorkspacePresentation
    let actions: WorkspaceActions
    let confirmClose: (Surface) -> Void

    var body: some View {
        Section {
            Menu("Move Tab", systemImage: "arrow.up.arrow.down") {
                if row.canMoveUp {
                    Button("Move Up", systemImage: "arrow.up") { move(presentation.moveUpOps(row.surface)) }
                }
                if row.canMoveDown {
                    Button("Move Down", systemImage: "arrow.down") { move(presentation.moveDownOps(row.surface)) }
                }
                ForEach(row.moveTargets, id: \.self) { region in
                    Button(Self.moveTitle(region)) { move(presentation.moveOps(row.surface, to: region)) }
                }
            }
            if row.canClose {
                Button(closeTitle, systemImage: "xmark", role: .destructive) { confirmClose(row.surface) }
            }
        }
    }

    private var closeTitle: LocalizedStringKey {
        if case .terminal = row.surface { "Close Terminal" } else { "Close Tab" }
    }

    private func move(_ ops: [LayoutOp]) {
        Task { _ = await actions.apply(ops) }
    }

    static func moveTitle(_ region: LayoutRegion) -> LocalizedStringKey {
        switch region {
        case .main: "Move to Main"
        case .side: "Move to Side"
        case .bottom: "Move to Bottom"
        }
    }
}

/// New Tab… (#435, a sheet since #1262): the area on top (Side by default), then the kinds; tapping one creates it there
/// and shows it. Rows read as plain text; a kind the session holds one of and has open is dimmed, marked Open and disabled.
struct NewTabSheet: View {
    let layout: SessionLayout
    let actions: WorkspaceActions
    @Environment(\.dismiss) private var dismiss

    @State private var region = NewTabKind.defaultRegion

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Area", selection: $region) {
                        ForEach(WorkspacePresentation.regions, id: \.self) { region in
                            Text(TabsMenu.title(region)).tag(region)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .accessibilityIdentifier("workspace.newTab.region")
                    .accessibilityValue(region.rawValue)
                }
                Section {
                    ForEach(NewTabKind.allCases) { kind in
                        let available = kind.isAvailable(in: layout)
                        Button {
                            dismiss()
                            Task { await actions.open(kind, in: region) }
                        } label: {
                            // A list of choices, not links: plain text, the one already open dimmed and saying so.
                            HStack {
                                Label(kind.title, systemImage: kind.symbol)
                                Spacer()
                                if !available { Text("Open").foregroundStyle(.secondary) }
                            }
                            .foregroundStyle(available ? .primary : .secondary)
                        }
                        .disabled(!available)
                        .accessibilityValue(available ? Text(verbatim: "") : Text("Open"))
                        .accessibilityIdentifier("workspace.newTab.kind.\(kind.rawValue)")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("New Tab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .accessibilityIdentifier("workspace.newTab.cancel")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.newTab.sheet")
    }
}
