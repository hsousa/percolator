import AppKit
import PercolatorUI
import SwiftUI

/// What the sidebar's toolbar item needs of the split around it (`ShellSplit`).
struct ShellSidebar {
    let isCollapsed: Bool
    let width: CGFloat
    let alignment: ToolbarAlignment
    let toggle: @MainActor () -> Void
}

extension EnvironmentValues {
    @Entry var shellSidebar: ShellSidebar?
}

/// Puts the title's tile on the regions' leading edge (#1560): the sidebar's one toolbar item gets the width that leaves the
/// tile there. AppKit's margins (where the item starts, the gap to the title) are measured, never assumed: they differ in
/// full screen.
@MainActor @Observable final class ToolbarAlignment {
    private(set) var itemStart: CGFloat = 96
    private(set) var gap: CGFloat = 4
    @ObservationIgnored private weak var item: NSView?
    @ObservationIgnored private weak var tile: NSView?
    @ObservationIgnored private var isPending = false

    func itemWidth(sidebar width: CGFloat) -> CGFloat { max(0, width + RegionCard.safeAreaGap - gap - itemStart) }

    enum Role { case item, tile }

    /// `view` moved, resized or came into a window. Read on the next turn: the toolbar moves its items one after the other.
    func moved(_ view: NSView, _ role: Role) {
        switch role {
        case .item: item = view
        case .tile: tile = view
        }
        guard !isPending else { return }
        isPending = true
        DispatchQueue.main.async { [weak self] in
            self?.isPending = false
            self?.measure()
        }
    }

    /// Neither margin depends on the item's width, so one reading settles it.
    private func measure() {
        guard let item, let window = item.window else { return }
        let itemFrame = item.convert(item.bounds, to: nil)
        guard itemFrame.width > 0 else { return }
        if abs(itemFrame.minX - itemStart) > 0.25 { itemStart = itemFrame.minX }
        guard let tile, tile.window === window else { return }
        let tileStart = tile.convert(tile.bounds, to: nil).minX
        if tileStart >= itemFrame.maxX, abs(tileStart - itemFrame.maxX - gap) > 0.25 { gap = tileStart - itemFrame.maxX }
    }
}

/// Reports a toolbar view's moves to `ToolbarAlignment`: each toolbar item is a hosting view of its own, so SwiftUI
/// geometry can't place one in the window. Draws nothing, takes no clicks.
struct ToolbarAlignmentProbe: NSViewRepresentable {
    let alignment: ToolbarAlignment
    let role: ToolbarAlignment.Role

    func makeNSView(context: Context) -> NSView { ProbeView(alignment: alignment, role: role) }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ProbeView: NSView {
        private let alignment: ToolbarAlignment
        private let role: ToolbarAlignment.Role
        private var observers: [NSObjectProtocol] = []

        init(alignment: ToolbarAlignment, role: ToolbarAlignment.Role) {
            self.alignment = alignment
            self.role = role
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        /// The toolbar moves the item's own containers: any ancestor's frame is this view's place in the window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard window != nil else { return }
            var ancestor: NSView? = self
            while let view = ancestor {
                view.postsFrameChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification, object: view, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
                ancestor = view.superview
            }
            report()
        }

        private func report() { alignment.moved(self, role) }
    }
}

/// The sidebar's buttons as ONE toolbar item, as wide as leaves the title after it at the regions' edge. Separate items
/// with a spacer can't: AppKit gives every item a least width, so the title jumps. Hidden sidebar: only the toggle.
struct ShellSidebarToolbarItem<Menus: View>: View {
    let sidebar: ShellSidebar
    @ViewBuilder let menus: Menus

    var body: some View {
        HStack(spacing: Spacing.s) {
            if !sidebar.isCollapsed {
                Spacer(minLength: 0)
                menus
            }
            Button("Toggle Sidebar", systemImage: "sidebar.leading", action: sidebar.toggle)
                .help("Show or hide the sidebar (⌃⌘S)")
                .toolbarGlass(width: 36)
                .accessibilityLabel(sidebar.isCollapsed ? "Show Sidebar" : "Hide Sidebar")
                .accessibilityIdentifier("sidebar-toggle")
        }
        // A container, or the toolbar item's own label (the first menu's, "Add") lands on the toggle.
        .accessibilityElement(children: .contain)
        .padding(.trailing, Spacing.xs)
        .frame(width: sidebar.isCollapsed ? nil : sidebar.alignment.itemWidth(sidebar: sidebar.width))
        .background { ToolbarAlignmentProbe(alignment: sidebar.alignment, role: .item) }
    }
}

extension View {
    /// A button or menu inside a toolbar item on glass of its own, at the size of the system's.
    func toolbarGlass(width: CGFloat, isMenu: Bool = false) -> some View {
        labelStyle(ToolbarGlassLabel(width: width, showsChevron: isMenu))
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .font(.system(size: 15))
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// Sized here, inside the button: a plain button or menu takes clicks only where its label is, and between the symbol and
/// the chevron there is nothing.
private struct ToolbarGlassLabel: LabelStyle {
    let width: CGFloat
    let showsChevron: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            if showsChevron { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)) }
        }
        .frame(width: width, height: 36)
        .contentShape(.capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel { _ in configuration.title }
    }
}
