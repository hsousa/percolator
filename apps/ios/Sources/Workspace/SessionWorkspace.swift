import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The selected session (#435): its daemon layout without tab strips. Compact width shows one tab; regular width shows
/// main's tab beside one secondary column (side or bottom). The tab button's popover lists every open tab by area and
/// changes the layout only through the daemon (`WorkspaceActions`). Rules: PercolatorUI `WorkspacePresentation`.
/// Showing the session clears its unread mark while the app is in front (`SessionsListRules.marksSeen`).
struct SessionWorkspace: View {
    let session: Session
    let host: HostConnection
    /// The host's registries; nil for a moment after the host is added or its store replaced (`HostScopes`).
    let scope: HostScope?
    /// The window's composer drafts (the shell's).
    let drafts: ComposerDrafts
    let testAttachFile: URL?
    @Binding var scene: ClientSceneState

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// Revealed tabs not shown since (#67): the dots. Memory only.
    @State private var unseen: Set<Surface> = []
    /// The side or bottom region picked last: the secondary column's (regular width). Memory only.
    @State private var lastSecondary: LayoutRegion?
    @State private var showsTabs = false
    /// The next popover opens on its New Tab page (the empty state's button).
    @State private var startsOnNewTab = false
    @State private var errorMessage: String?
    @State private var confirmingClose: TabCloseConfirmation?

    private var isCompact: Bool { sizeClass != .regular }

    private var presentation: WorkspacePresentation {
        WorkspacePresentation(
            session: session, selection: scene.selections[session.id.description] ?? SurfaceSelection(),
            focus: scene.focus(in: session), lastSecondary: lastSecondary, unseen: unseen, isCompact: isCompact
        )
    }

    private var actions: WorkspaceActions {
        WorkspaceActions(
            store: host.store, session: session, isCompact: isCompact, scene: $scene, lastSecondary: $lastSecondary,
            errorMessage: $errorMessage
        )
    }

    private var projectName: String? { host.store.projects.first { $0.id == session.projectID }?.name }

    var body: some View {
        let presentation = presentation
        content(presentation)
            // A marker behind the content, never a container around it: SwiftUI merges a container with the one the
            // shown surface makes, and one of the two ids (`agent-surface`) is lost.
            .background {
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel(session.name)
                    .accessibilityIdentifier("session.detail")
            }
            .navigationTitle(session.name)
            .navigationSubtitle(subtitle(presentation))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar(presentation) }
            .onChange(of: presentation.prunedUnseen) { _, pruned in if pruned != unseen { unseen = pruned } }
            .task(id: SeenKey(id: session.id, unread: session.unread, active: scenePhase == .active)) {
                guard SessionsListRules.marksSeen(session, isActive: scenePhase == .active) else { return }
                _ = try? await host.store.markSeen(session.id)
            }
            .task(id: ObjectIdentifier(host.store)) { await followReveals() }
            .alert("Couldn’t change the tabs", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .alert(
                confirmingClose?.title ?? "", isPresented: Binding(
                    get: { confirmingClose != nil }, set: { if !$0 { confirmingClose = nil } }
                ), presenting: confirmingClose
            ) { confirmation in
                Button(confirmation.confirmLabel, role: .destructive) {
                    Task { await actions.close(confirmation.surface) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { confirmation in
                Text(confirmation.message)
            }
    }

    @ViewBuilder private func content(_ presentation: WorkspacePresentation) -> some View {
        if presentation.isEmpty {
            NoTabsView {
                startsOnNewTab = true
                showsTabs = true
            }
        } else if isCompact {
            surface(presentation.compactShown)
        } else {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    column(presentation.mainShown, caption: true)
                    if presentation.secondaryRegion != nil {
                        Divider()
                        column(presentation.secondaryShown, caption: true)
                            .frame(width: proxy.size.width * presentation.layout.sideFraction.clamped(to: 0.3 ... 0.5))
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("workspace.secondary")
                            .transition(.move(edge: .trailing))
                    }
                }
            }
        }
    }

    private func column(_ surface: Surface?, caption: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if caption, let surface {
                let tab = TabPresentation(surface: surface, session: session)
                Label(tab.title, systemImage: tab.symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Spacing.l)
                    .padding(.top, Spacing.s)
            }
            self.surface(surface)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The agent surface (#982); every other surface is a placeholder until its iOS twin lands (#437-#444).
    @ViewBuilder private func surface(_ surface: Surface?) -> some View {
        if case .agent(let id)? = surface {
            if let scope, scope.store === host.store {
                // No `.id`: one tab for every agent shown here (ADR 0016).
                AgentTab(
                    agentID: id, session: session, scope: scope, hostName: host.name,
                    hasSurfaceFocus: presentation.holdsSurfaceFocus(.agent(id)), drafts: drafts,
                    testAttachFile: testAttachFile, scene: $scene
                )
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if let surface {
            SurfacePlaceholderView(placeholder: SurfacePlaceholder(surface: surface, session: session, hostName: host.name))
        } else {
            Color.clear
        }
    }

    private func subtitle(_ presentation: WorkspacePresentation) -> String {
        let shown = isCompact ? presentation.compactShown.map { TabPresentation(surface: $0, session: session).title } : nil
        return [shown, projectName, isCompact ? nil : host.name].compactMap(\.self).joined(separator: " · ")
    }

    @ToolbarContentBuilder private func toolbar(_ presentation: WorkspacePresentation) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            TabsButton(
                presentation: presentation, isPresented: $showsTabs, startsOnNewTab: $startsOnNewTab,
                actions: actions, confirmClose: confirmClose
            )
        }
        if !isCompact, presentation.canToggleSecondary {
            ToolbarItem(placement: .topBarTrailing) {
                let shown = presentation.secondaryRegion != nil
                Button(shown ? "Hide Side Column" : "Show Side Column", systemImage: "sidebar.trailing") {
                    Task { await actions.toggleSecondary(show: !shown) }
                }
                .accessibilityIdentifier("workspace.secondary.toggle")
            }
        }
    }

    /// Asks first where the shared rule says so (an agent tab); closes at once otherwise.
    private func confirmClose(_ surface: Surface) {
        if let confirmation = TabCloseConfirmation(closing: surface, in: session) {
            confirmingClose = confirmation
        } else {
            Task { await actions.close(surface) }
        }
    }

    /// `layout.revealed` (#67): selects the tab in its region (`ClientSceneState.reveal`); regular width shows it (its
    /// column switches to that region), compact keeps what it shows and dots the tab.
    private func followReveals() async {
        for await reveal in host.store.layoutReveals() {
            guard let current = host.store.session(reveal.sessionID), current.id == session.id else { continue }
            let before = presentation
            // Compact shows main's selection when nothing has focus: pin what is shown, so the reveal never switches it.
            if before.isCompact, scene.focus(in: current) == nil, let shown = before.compactShown {
                scene.setFocus(shown, in: current)
            }
            guard scene.reveal(reveal, on: host.ref, session: current) else { continue }
            if !isCompact, let region = current.effectiveLayout.region(of: reveal.surface), region != .main {
                lastSecondary = region
            }
            unseen = before.isCompact ? before.unseen(afterRevealing: reveal.surface, current: unseen) : unseen
        }
    }

    private struct SeenKey: Equatable {
        let id: SessionID
        let unread: Bool
        let active: Bool
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}

/// A tab without an iOS surface yet: its symbol, title and where to use it. Never a blank view.
struct SurfacePlaceholderView: View {
    let placeholder: SurfacePlaceholder

    var body: some View {
        ContentUnavailableView {
            Label(placeholder.title, systemImage: placeholder.symbol)
        } description: {
            Text(placeholder.message)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workspace.placeholder")
    }
}

/// Safety net: a session whose layout lost every tab (the core agent's can't be closed).
private struct NoTabsView: View {
    let newTab: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No tabs open", systemImage: "rectangle.stack")
        } description: {
            Text("Every tab of this session was closed.")
        } actions: {
            Button("New Tab…", systemImage: "plus", action: newTab)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("workspace.empty.newTab")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.empty")
    }
}
