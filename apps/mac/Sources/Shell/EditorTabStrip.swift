import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A region's tab strip: reorderable tabs with a close button, the same in every region (main, bottom, side). A drop
/// only sends layout ops; the order changes when the daemon's `session.upserted` arrives.
struct EditorTabStrip: View {

    let session: Session
    let region: LayoutRegion
    let surfaces: [Surface]
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let isHome = self.isHome
        // The home's Home tab leads main and stays there: outside the reorderable tabs, with no close affordance.
        let pinned: Surface? = isHome && region == .main && surfaces.first == .home ? .home : nil
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.xs) {
                if let pinned { tab(pinned, isHome: isHome) }
                ForEach(surfaces.filter { $0 != pinned }) { surface in
                    tab(surface, isHome: isHome)
                }
                .reorderable()
            }
            .padding(.horizontal, Spacing.m)
            .reorderContainer(for: Surface.self) { difference in
                let before: String? = if case .before(let id) = difference.destination.position { id } else { nil }
                let ops = TabReorder.ops(moving: difference.sources, before: before, in: region, surfaces: surfaces, pinned: pinned)
                guard !ops.isEmpty else { return }
                Task { await actions.reorder(ops, in: session) }
            }
        }
        .frame(height: 32)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func tab(_ surface: Surface, isHome: Bool) -> some View {
        TabItem(
            surface: surface, presentation: TabPresentation(surface: surface, session: session), favicon: favicon(for: surface),
            isSelected: surface == selected, isCloseable: session.canClose(surface, isHome: isHome),
            select: { scene.select(surface, in: session) },
            close: { requestClose(surface) }
        )
    }

    /// A browser tab's favicon from this window's page; nil keeps the symbol (globe).
    private func favicon(for surface: Surface) -> NSImage? {
        guard case .browser(let id) = surface else { return nil }
        return scene.existingBrowserPage(id)?.favicon
    }

    /// The session is its project's home.
    private var isHome: Bool { host.store.projects.first { $0.id == session.projectID }?.homeSessionID == session.id }

    private var actions: WorkspaceActions { WorkspaceActions(store: host.store, scene: scene) }

    /// Closes at once, or asks first (the window's alert) when closing would lose an agent's tab or end a hand-off.
    private func requestClose(_ surface: Surface) {
        if let confirmation = TabCloseConfirmation(closing: surface, in: session, providerName: { [store = host.store] id in
            ProviderDisplay.name(for: store.providerInfo(for: id))
        }) {
            scene.closeConfirmation = confirmation
        } else {
            Task { await actions.close(surface, in: session) }
        }
    }
}

private struct TabItem: View {
    let surface: Surface
    let presentation: TabPresentation
    let favicon: NSImage?
    let isSelected: Bool
    let isCloseable: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            if let favicon {
                Image(nsImage: favicon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 14, height: 14)
            } else {
                Image(systemName: presentation.symbol)
                    .foregroundStyle(presentation.isExited ? .secondary : .primary)
            }
            Text(presentation.title)
                .font(.callout)
                .lineLimit(1)
            if isCloseable {
                Button("Close Tab", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .accessibilityIdentifier("tab-close-\(surface.id)")
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
        .background(isSelected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onMiddleClick { if isCloseable { close() } }
        .contextMenu { if isCloseable { Button("Close Tab", action: close) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tab-\(surface.id)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Select Tab", select)
    }
}
