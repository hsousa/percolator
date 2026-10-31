import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A region's tab strip: reorderable tabs with a close button. `.editor` is the main region's Xcode-style strip,
/// `.compact` the smaller one the bottom panel and inspector use. A drop only sends layout ops; the order changes
/// when the daemon's `session.upserted` arrives.
struct EditorTabStrip: View {
    enum Style { case editor, compact }

    let session: Session
    let region: LayoutRegion
    let surfaces: [Surface]
    let selected: Surface?
    let style: Style
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.xs) {
                ForEach(surfaces) { surface in
                    TabItem(
                        surface: surface, presentation: TabPresentation(surface: surface, session: session),
                        isSelected: surface == selected, style: style, isCloseable: session.canClose(surface),
                        select: { scene.select(surface, in: session) },
                        close: { requestClose(surface) }
                    )
                }
                .reorderable()
            }
            .padding(.horizontal, Spacing.m)
            .reorderContainer(for: Surface.self) { difference in
                let before: String? = if case .before(let id) = difference.destination.position { id } else { nil }
                let ops = TabReorder.ops(moving: difference.sources, before: before, in: region, surfaces: surfaces)
                guard !ops.isEmpty else { return }
                Task { await actions.reorder(ops, in: session) }
            }
        }
        .frame(height: style == .editor ? 32 : 26)
        .scrollBounceBehavior(.basedOnSize)
    }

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
    let isSelected: Bool
    let style: EditorTabStrip.Style
    let isCloseable: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: presentation.symbol)
                .foregroundStyle(presentation.isExited ? .secondary : .primary)
            Text(presentation.title)
                .font(style == .editor ? .callout : .caption)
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
        .contextMenu { if isCloseable { Button("Close Tab", action: close) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tab-\(surface.id)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Select Tab", select)
    }
}
