import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The workspace's tab button (#435): icon only, a dot while a revealed tab is unseen. Its popover lists the open tabs
/// by area (Main, Side, Bottom): tap shows one; swipe closes; long-press moves or closes. Its last row pushes New Tab….
struct TabsButton: View {
    let presentation: WorkspacePresentation
    @Binding var isPresented: Bool
    @Binding var startsOnNewTab: Bool
    let actions: WorkspaceActions
    let confirmClose: (Surface) -> Void

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Label("Tabs", systemImage: "square.stack")
                .overlay(alignment: .topTrailing) {
                    if presentation.hasUnseen {
                        Circle().fill(Color.accentColor).frame(width: 8, height: 8).offset(x: 3, y: -3)
                            .accessibilityHidden(true)
                    }
                }
        }
        .accessibilityLabel(presentation.hasUnseen ? "Tabs, new tab revealed" : "Tabs")
        .accessibilityIdentifier("workspace.tabs")
        .popover(isPresented: $isPresented) {
            TabsPopover(
                presentation: presentation, startsOnNewTab: startsOnNewTab, actions: actions,
                dismiss: { isPresented = false }, confirmClose: confirmClose
            )
            .presentationCompactAdaptation(.popover)
            .onDisappear { startsOnNewTab = false }
        }
    }
}

private enum TabsPage: Hashable {
    case newTab
}

private struct TabsPopover: View {
    let presentation: WorkspacePresentation
    let startsOnNewTab: Bool
    let actions: WorkspaceActions
    let dismiss: () -> Void
    let confirmClose: (Surface) -> Void

    @State private var path: [TabsPage] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(presentation.sections) { section in
                    // The id goes on the header: on the Section it replaces every row's own id.
                    Section {
                        ForEach(section.rows) { row in
                            TabRow(row: row, presentation: presentation, actions: actions, dismiss: dismiss, confirmClose: confirmClose)
                        }
                    } header: {
                        Text(Self.title(section.region))
                            .accessibilityIdentifier("workspace.section.\(section.region.rawValue)")
                    }
                }
                Section {
                    NavigationLink(value: TabsPage.newTab) {
                        Label("New Tab…", systemImage: "plus")
                    }
                    .accessibilityIdentifier("workspace.newTab")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Tabs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: TabsPage.self) { _ in
                NewTabPage(layout: presentation.layout, actions: actions, dismiss: dismiss)
            }
        }
        .frame(width: 320, height: 480)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.tabs.popover")
        .onAppear { if startsOnNewTab { path = [.newTab] } }
    }

    static func title(_ region: LayoutRegion) -> LocalizedStringKey {
        switch region {
        case .main: "Main"
        case .side: "Side"
        case .bottom: "Bottom"
        }
    }
}

private struct TabRow: View {
    let row: WorkspacePresentation.Row
    let presentation: WorkspacePresentation
    let actions: WorkspaceActions
    let dismiss: () -> Void
    let confirmClose: (Surface) -> Void

    var body: some View {
        Button {
            dismiss()
            Task { await actions.show(row.surface) }
        } label: {
            HStack(spacing: Spacing.m) {
                Label(row.title, systemImage: row.symbol)
                    .fontWeight(row.isShown ? .semibold : .regular)
                    .foregroundStyle(row.isExited ? .secondary : .primary)
                    .lineLimit(1)
                Spacer(minLength: Spacing.s)
                if let added = row.added, let removed = row.removed {
                    Text(verbatim: added).foregroundStyle(Color.diffAdded)
                    Text(verbatim: removed).foregroundStyle(Color.diffRemoved)
                }
                if row.isExited { Text("Exited").foregroundStyle(.secondary) }
                if row.isUnseen {
                    Circle().fill(Color.accentColor).frame(width: 8, height: 8).accessibilityHidden(true)
                }
                if row.isShown {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
            .font(.body.monospacedDigit())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(row.isShown ? "selected" : (row.isUnseen ? "new" : ""))
        .accessibilityIdentifier("workspace-tab-\(row.surface.id)")
        .swipeActions(edge: .trailing) {
            if row.canClose {
                Button("Close", systemImage: "xmark", role: .destructive) { confirmClose(row.surface) }
            }
        }
        .contextMenu {
            if row.canMoveUp {
                Button("Move Up", systemImage: "arrow.up") { move(presentation.moveUpOps(row.surface)) }
            }
            if row.canMoveDown {
                Button("Move Down", systemImage: "arrow.down") { move(presentation.moveDownOps(row.surface)) }
            }
            ForEach(row.moveTargets, id: \.self) { region in
                Button(Self.moveTitle(region)) { move(presentation.moveOps(row.surface, to: region)) }
            }
            if row.canClose {
                Divider()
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

/// New Tab… (#435): the area on top (Side by default), then the kinds; tapping one creates it there and shows it. A kind
/// the session holds one of and has open is disabled.
private struct NewTabPage: View {
    let layout: SessionLayout
    let actions: WorkspaceActions
    let dismiss: () -> Void

    @State private var region = NewTabKind.defaultRegion

    var body: some View {
        List {
            Section {
                Picker("Area", selection: $region) {
                    ForEach(WorkspacePresentation.regions, id: \.self) { region in
                        Text(TabsPopover.title(region)).tag(region)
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
        .toolbar(.visible, for: .navigationBar)
    }
}
