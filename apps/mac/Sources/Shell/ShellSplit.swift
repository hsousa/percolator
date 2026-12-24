import PercolatorUI
import SwiftUI

/// The window's sidebar and detail (#1560, ADR 0057), in place of `NavigationSplitView`, whose sidebar brings glass of its
/// own and with it a seam. ONE live sidebar: hidden, it slides out and keeps its place in the tree (scroll, sheets).
struct ShellSplit<Sidebar: View, Detail: View>: View {
    let scene: SceneModel
    @ViewBuilder let sidebar: Sidebar
    @ViewBuilder let detail: Detail
    /// The divider's position while it is dragged; the window keeps the width once the drag ends.
    @State private var dragWidth: CGFloat?
    @State private var alignment = ToolbarAlignment()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The window's width; 0 before the first layout.
    @State private var total: CGFloat = 0

    private var width: CGFloat { SidebarWidth.fitting(dragWidth ?? scene.sidebarWidth, in: total) }

    var body: some View {
        let collapsed = scene.sidebarCollapsed
        ZStack(alignment: .leading) {
            sidebar
                .frame(width: width)
                .offset(x: collapsed ? -width : 0)
                .opacity(collapsed ? 0 : 1)
                .allowsHitTesting(!collapsed)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Sidebar")
                .accessibilityIdentifier("sidebar-column")
                .accessibilityHidden(collapsed)
            // After the sidebar in the tree: toolbar items are collected in tree order.
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, collapsed ? 0 : width)
            if !collapsed { divider }
        }
        // The window's least width: the sidebar gives way to it before the detail does (`SidebarWidth.fitting`).
        .frame(minWidth: SidebarWidth.leastDetail + (collapsed ? 0 : SidebarWidth.range.lowerBound), maxWidth: .infinity,
               maxHeight: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { total = $0 }
        .coordinateSpace(.named("shell-split"))
        // Hidden with the divider held (⌃⌘S): the drag ends without `onEnded`.
        .onChange(of: collapsed) { dragWidth = nil }
        .environment(\.shellSidebar, ShellSidebar(
            isCollapsed: collapsed, width: width, alignment: alignment, toggle: { [scene] in scene.toggleSidebar() }))
    }

    /// Invisible: the surface has no edge there. Dragged far below the least width it hides the sidebar; a double-click
    /// goes back to the standard width.
    private var divider: some View {
        Color.clear
            .frame(width: RegionCard.handle)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .highPriorityGesture(TapGesture(count: 2).onEnded {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { scene.setSidebarWidth(SidebarWidth.standard) }
            })
            .gesture(
                DragGesture(coordinateSpace: .named("shell-split"))
                    .onChanged { value in
                        // Stops at the least width; only the release collapses.
                        dragWidth = if case .width(let width) = SidebarWidth.drag(to: value.location.x) { width } else { SidebarWidth.range.lowerBound }
                    }
                    .onEnded { value in
                        switch SidebarWidth.drag(to: value.location.x) {
                        case .width(let width): scene.setSidebarWidth(width)
                        case .collapse: scene.setSidebarCollapsed(true)
                        }
                        dragWidth = nil
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Sidebar width")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in
                let step: CGFloat = direction == .increment ? 20 : -20
                scene.setSidebarWidth(SidebarWidth.bounded(width + step))
            }
            .accessibilityIdentifier("sidebar-divider")
            .offset(x: width - RegionCard.handle / 2)
    }
}
