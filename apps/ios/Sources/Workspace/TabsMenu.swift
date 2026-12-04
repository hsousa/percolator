import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The workspace's title (#1262): a menu naming the pane shown (icon, name, chevron; a dot on the chevron while a revealed
/// tab is unseen), the session under it. It lists the open tabs by area (Main, Side, Bottom): tap shows one. Then the shown
/// pane's Move ▸ and Close (a system menu row has no long-press of its own: a nested menu's `primaryAction` is ignored,
/// its tap opens the submenu), then Full Screen, Split With and New Tab…. Rules: PercolatorUI `WorkspacePresentation`.
struct TabsMenu: View {
    let presentation: WorkspacePresentation
    let subtitle: String
    let actions: WorkspaceActions
    let newTab: () -> Void
    let confirmClose: (Surface) -> Void

    var body: some View {
        Menu {
            ForEach(presentation.sections) { section in
                Section(Self.title(section.region)) {
                    ForEach(section.rows) { row in
                        Button { Task { await actions.show(row.surface) } } label: {
                            Label(row.title, systemImage: row.menuSymbol)
                            if let detail = row.detail { Text(verbatim: detail) }
                        }
                    }
                }
            }
            // Items carry no ids: a system menu drops them (UI tests find them by title).
            if let row = presentation.titleRow {
                PaneActions(row: row, presentation: presentation, actions: actions, confirmClose: confirmClose)
            }
            Section {
                // Full screen and the local split come with their own issues (#1261): listed, not yet wired. An empty
                // submenu isn't drawn, so Split With lists the tabs it will pair with.
                Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {}
                    .disabled(true)
                // A disabled submenu still opens (`.disabled` on it is ignored): its items are disabled.
                Menu("Split With", systemImage: "rectangle.split.2x1") {
                    ForEach(presentation.sections.flatMap(\.rows).filter { !$0.isShown }) { row in
                        Button(row.title, systemImage: row.symbol) {}.disabled(true)
                    }
                }
                Button("New Tab…", systemImage: "plus", action: newTab)
            }
        } label: {
            TitleLabel(row: presentation.titleRow, subtitle: subtitle, hasUnseen: presentation.hasUnseen)
        }
        .menuOrder(.fixed)
        .accessibilityLabel(presentation.titleAccessibilityLabel)
        .accessibilityIdentifier("workspace.tabs")
    }

    static func title(_ region: LayoutRegion) -> LocalizedStringKey {
        switch region {
        case .main: "Main"
        case .side: "Side"
        case .bottom: "Bottom"
        }
    }
}

/// The pane's icon and name with a chevron (its dot = an unseen reveal), the session under them; 44 pt tall.
private struct TitleLabel: View {
    let row: WorkspacePresentation.Row?
    let subtitle: String
    let hasUnseen: Bool

    var body: some View {
        VStack(spacing: 0) {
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
/// and shows it. A kind the session holds one of and has open is disabled.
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
                        Button {
                            dismiss()
                            Task { await actions.open(kind, in: region) }
                        } label: {
                            Label(kind.title, systemImage: kind.symbol)
                        }
                        .disabled(!kind.isAvailable(in: layout))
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
