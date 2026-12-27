import PercolatorProtocol
import SwiftUI

/// iOS pane controls in the nav bar (#1264): every control one size, each pane at most two glass groups.
public enum PaneBarMetrics {
    /// The one control size (width and height) of every pane control and the title menu's chip.
    public static let control: CGFloat = 44
    public static let maxGroups = 2
}

extension FilePreviewPresentation {
    /// A preview pane's nav-bar controls on iOS (#1264): Source and Share as one group, File/Changes and Copy Path under ⋯.
    public struct PaneBar: Equatable, Sendable {
        public enum Primary: Equatable, Sendable { case source, share }
        public enum More: Equatable, Sendable { case mode, copyPath }

        public var primary: [Primary]
        public var more: [More]

        public var groupCount: Int { (primary.isEmpty ? 0 : 1) + (more.isEmpty ? 0 : 1) }
    }

    /// Source only while the file shows (not its changes), Share where the host shares; File/Changes only with changes.
    public static func paneBar(_ toolbar: Toolbar, offersChanges: Bool, shown: Mode) -> PaneBar {
        var primary: [PaneBar.Primary] = []
        if toolbar.sourceToggle, shown == .file { primary.append(.source) }
        if toolbar.share { primary.append(.share) }
        return PaneBar(primary: primary, more: (offersChanges ? [.mode] : []) + [.copyPath])
    }
}

/// A pane's nav-bar controls as its surface publishes them (`View.paneBar`): the iOS workspace draws them trailing in
/// that pane's part of the bar (#1264). Equal by `key` (the surface's identity + every value the controls show), so a
/// new view is taken only when what they show changes; their actions and bindings reach the surface's live state.
/// Main actor only (SwiftUI's preference pass).
public struct PaneBarContent: Equatable, @unchecked Sendable {
    let id: AnyHashable
    private let key: any Equatable
    private let sameKey: (any Equatable) -> Bool
    public let view: AnyView
    /// The pane title's second line the surface asks for (a simulator's device); nil = the workspace's own.
    public let subtitle: String?
    /// The tab whose surface published them (`View.paneBarSurface`, set inside that surface's own subtree): a pane shows
    /// them only while it shows that tab (#1284: a leaving surface's controls can reach the pane after it switched).
    public private(set) var surface: Surface?

    init<Key: Equatable>(id: AnyHashable, key: Key, subtitle: String? = nil, view: AnyView) {
        self.id = id
        self.key = key
        sameKey = { ($0 as? Key) == key }
        self.subtitle = subtitle
        self.view = view
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.subtitle == rhs.subtitle && lhs.surface == rhs.surface && lhs.sameKey(rhs.key)
    }

    /// The same controls, named as `surface`'s.
    public func tagged(_ surface: Surface) -> PaneBarContent {
        var tagged = self
        tagged.surface = surface
        return tagged
    }
}

/// The nearest pane's controls (the first one published wins: a pane holds one surface).
public struct PaneBarKey: PreferenceKey {
    public static var defaultValue: PaneBarContent? { nil }

    public static func reduce(value: inout PaneBarContent?, nextValue: () -> PaneBarContent?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// Names the controls this tab's surface publishes as `surface`'s (#1284). Put it on the surface itself, never around
    /// the pane: a parent's closure already names the pane's next tab while the leaving one still publishes.
    public func paneBarSurface(_ surface: Surface) -> some View {
        transformPreference(PaneBarKey.self) { $0 = $0?.tagged(surface) }
    }

    /// Publishes this surface's nav-bar controls. `id` names the surface (another tab or device is a new id), `key`
    /// holds every value `content` shows; `subtitle` goes under the pane's title.
    func paneBar(
        id: some Hashable, key: some Equatable, subtitle: String? = nil, @ViewBuilder content: () -> some View
    ) -> some View {
        preference(key: PaneBarKey.self, value: PaneBarContent(
            id: AnyHashable(id), key: key, subtitle: subtitle, view: AnyView(content())))
    }
}

extension View {
    /// A project's Overview in its workspace (#1636): the gear that opens the project's settings.
    public func projectOverviewBar(of project: ProjectID, openSettings: @escaping @MainActor () -> Void) -> some View {
        paneBar(id: project, key: 0) {
            PaneBarGroup {
                PaneBarButton(
                    systemImage: "gearshape", title: Text("Project Settings", bundle: #bundle), id: "project-page-settings", action: openSettings)
            }
        }
    }
}

/// One glass group of 44 pt pane controls (#1264).
struct PaneBarGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .glassEffect(in: .capsule)
            .fixedSize()
    }
}

/// A 44 pt icon-only pane control: `.help` + accessibility label and id.
struct PaneBarButton: View {
    let systemImage: String
    let title: Text
    let id: String
    var enabled = true
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) { PaneBarIcon(systemImage: systemImage) }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityIdentifier(id)
    }
}

/// A pane control's glyph in its 44 pt square (buttons and menu labels).
public struct PaneBarIcon: View {
    let systemImage: String

    public init(systemImage: String) {
        self.systemImage = systemImage
    }

    public var body: some View {
        Image(systemName: systemImage)
            .font(BarSymbol.font)
            .frame(width: PaneBarMetrics.control, height: PaneBarMetrics.control)
            .contentShape(.rect)
    }
}

/// A 44 pt ⋯ menu (a toolbar's system menu style would size it 56 × 36).
public struct PaneBarMenu<Content: View>: View {
    var systemImage = "ellipsis"
    @ViewBuilder let content: Content

    public init(systemImage: String = "ellipsis", @ViewBuilder content: () -> Content) {
        self.systemImage = systemImage
        self.content = content()
    }

    public var body: some View {
        Menu { content } label: { PaneBarIcon(systemImage: systemImage) }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .frame(width: PaneBarMetrics.control, height: PaneBarMetrics.control)
            .contentShape(.rect)
    }
}
