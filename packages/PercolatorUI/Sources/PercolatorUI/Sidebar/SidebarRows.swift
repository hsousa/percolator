import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Where a session row hangs in its project's tree (#894): its project header's leading padding and whether it is the
/// project's last top-level session (└) or another follows (├).
public struct SidebarTreePosition: Equatable, Sendable {
    public var projectLeading: CGFloat
    /// A top-level row: no other top-level row follows (└). A child: it is its parent's last child.
    public var isLast: Bool
    public var nesting: SidebarTreeNesting

    public init(projectLeading: CGFloat, isLast: Bool, nesting: SidebarTreeNesting = .top) {
        self.projectLeading = projectLeading
        self.isLast = isLast
        self.nesting = nesting
    }
}

/// What a row is in the hierarchy (#704): an ordinary top-level row, a parent showing its children (a line leaves its
/// glyph), or a child one step in (`trunkContinues`: the project's trunk runs on past its run).
public enum SidebarTreeNesting: Equatable, Sendable {
    case top, parent
    case child(trunkContinues: Bool)

    /// `row`'s place in `section`: a child's trunk runs on past its run while another top-level row follows its parent;
    /// a parent draws a line to its children only while they are listed (not collapsed).
    public init(row: SidebarModel.Row, in section: SidebarModel.ProjectSection) {
        if row.isNested {
            let parent = section.rows.first { $0.id == row.parentID }
            self = .child(trunkContinues: parent.map(section.hasSiblingBelow) ?? false)
        } else {
            self = row.children != nil && !row.childrenCollapsed ? .parent : .top
        }
    }
}

/// A sidebar session row, always one line (#894): the state glyph at the tree's elbow, then the title (tail-truncated,
/// bold when unread) and, while an approval waits, the tool with
/// Allow / Deny below. Provider, account, branch, where it runs and the shared-folder marker are in the tooltip and the
/// accessibility label, no state wording or git changes in the row (#589).
///
/// The row fills the List row's width (so does its selection); its glyph sits at `gutterCentre(textInset:)` and its
/// title at `leadingInset` (`sessionTextInset(projectLeading:)`, both of the `sidebarGeometry`). The host gives the List row no
/// vertical inset: the row pads itself so its tree line is continuous from one row to the next.
///
/// Accessibility: the title is the one leaf element with the combined label and `rowID` (given here, so the host never
/// puts it on a wrapper); Allow / Deny, the children's disclosure and the ↗ to the parent are separate elements.
public struct SidebarSessionRowView: View {
    private let content: SidebarRowContent
    /// The title as drawn (an auto-rename typing in, #233); the accessibility label keeps `content.name`, whole.
    private let title: String?
    private let providerBadge: ProviderBadge.Label?
    private let leadingInset: CGFloat
    private let tree: SidebarTreePosition?
    private let rowID: String?
    private let respond: ((PermissionDecision) -> Void)?
    private let toggleChildren: (() -> Void)?
    private let openParent: ((SessionID) -> Void)?
    @Environment(\.sidebarGeometry) private var geometry

    public init(
        content: SidebarRowContent, title: String? = nil, providerBadge: ProviderBadge.Label? = nil,
        leadingInset: CGFloat = SidebarMetrics.sessionTextInset, tree: SidebarTreePosition? = nil, rowID: String? = nil,
        respond: ((PermissionDecision) -> Void)? = nil, toggleChildren: (() -> Void)? = nil,
        openParent: ((SessionID) -> Void)? = nil
    ) {
        self.content = content
        self.title = title
        self.providerBadge = providerBadge
        self.leadingInset = leadingInset
        self.tree = tree
        self.rowID = rowID
        self.respond = respond
        self.toggleChildren = toggleChildren
        self.openParent = openParent
    }

    public init(
        row: SidebarModel.Row, fallbackBranch: String? = nil, providerBadge: ProviderBadge.Label? = nil,
        leadingInset: CGFloat = SidebarMetrics.sessionTextInset, tree: SidebarTreePosition? = nil, rowID: String? = nil,
        respond: ((PermissionDecision) -> Void)? = nil
    ) {
        self.init(
            content: SidebarRowContent(row: row, fallbackBranch: fallbackBranch), providerBadge: providerBadge,
            leadingInset: leadingInset, tree: tree, rowID: rowID, respond: respond
        )
    }

    /// The title's accessibility element; the same whether or not Allow / Deny show.
    var leaf: SidebarRowLeaf { SidebarRowLeaf(content: content, provider: providerBadge?.name, identifier: rowID, value: nil) }

    public var body: some View {
        let style = SidebarRowStyle(content: content)
        let glyphLeading = max(0, geometry.gutterCentre(textInset: leadingInset) - geometry.glyph / 2)
        VStack(alignment: .leading, spacing: SidebarMetrics.lineSpacing) {
            HStack(spacing: 0) {
                StatusGlyph(content.displayGlyph, kind: content.kind, reservesSpace: true)
                    .modifier(GlyphHelp(content: content, provider: providerBadge?.name))
                    .sidebarAnchor(.glyph)
                    .padding(.leading, glyphLeading)
                SessionTitleLine(
                    content: content, title: title ?? content.name, weight: style.titleWeight, leaf: leaf, toggleChildren: toggleChildren,
                    openParent: openParent
                )
                    .padding(.leading, max(0, leadingInset - glyphLeading - geometry.glyph))
            }
            .frame(height: geometry.sessionLineHeight)
            if let tool = SidebarRowText.approvalTool(content.pending), let pending = content.pending {
                ApprovalPart(
                    tool: tool, pending: pending,
                    inlineWidth: SidebarMetrics.approvalWrapWidth - leadingInset - geometry.sessionTrailingPadding,
                    respond: respond
                )
                .padding(.leading, leadingInset)
                .transition(.opacity)
            }
        }
        .padding(.vertical, geometry.sessionVerticalPadding)
        .padding(.trailing, geometry.sessionTrailingPadding)
        // A fixed title line sits at the top (the elbow's y is then the same in every row); else the content is centred.
        .frame(
            maxWidth: .infinity, minHeight: geometry.sessionMinHeight,
            alignment: geometry.sessionLineHeight == nil ? .leading : .topLeading
        )
        .backgroundPreferenceValue(SidebarLayoutAnchors.self) { anchors in
            if let tree {
                GeometryReader { proxy in
                    SidebarTreeLine(
                        projectLeading: tree.projectLeading, isLast: tree.isLast, nesting: tree.nesting,
                        elbowY: geometry.sessionLineHeight == nil ? anchors[.title].map { proxy[$0].midY } : nil
                    )
                }
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: SidebarRowText.approvalTool(content.pending))
        .accessibilityElement(children: .contain)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
}

/// A project's header (#894): the tile and the name. The collapse chevron (`onToggleCollapse`, nil for none) sits where
/// the geometry says (`SidebarCollapsePlacement`: after the name while hovered or collapsed, or trailing, #977). Hovered,
/// `+` (new session) shows, also while selected; collapsed, the count and worst-state dot (`rollup`) trail the name,
/// the full wording in the tooltip and label ("7 · 2 need you"). `showsTrunk`: the tree's trunk leaves the tile's
/// bottom (the project has session rows below). `workspace`: the project's workspace (#1635), whose state shows at the
/// trailing edge while it has one, after everything else, and in the tooltip and label. The tile is the same size in every state, so the name never moves. The
/// name is the leaf element `project-header-<name>` (value = tint or `default`); the chevron (`project-collapse-<name>`)
/// and `+` (`new-session-<name>`) are separate elements beside it.
public struct SidebarProjectHeaderView: View {
    private let projectName: String
    private let icon: ProjectIcon
    private let iconImage: ProjectTileImage?
    private let tint: String?
    private let workspace: SidebarRowContent?
    private let rollup: SidebarModel.Rollup?
    private let collapsed: Bool
    private let showsTrunk: Bool
    private let selected: Bool
    private let hovering: Bool
    private let onNewSession: (() -> Void)?
    private let onToggleCollapse: (() -> Void)?
    private let leadingPadding: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sidebarGeometry) private var geometry

    /// `leadingPadding`: the tile's distance from the row's leading edge (the Mac's `SidebarMetrics.memberProjectLeading`
    /// or `topLevelProjectLeading`, else the geometry's `projectLeading`); session rows under it take its
    /// `sessionTextInset(projectLeading:)`.
    public init(
        projectName: String, icon: ProjectIcon, iconImage: ProjectTileImage? = nil, tint: String?,
        workspace: SidebarRowContent? = nil, rollup: SidebarModel.Rollup? = nil, collapsed: Bool = false, showsTrunk: Bool = false, selected: Bool, hovering: Bool,
        leadingPadding: CGFloat = SidebarMetrics.headerHorizontalPadding,
        onNewSession: (() -> Void)?, onToggleCollapse: (() -> Void)? = nil
    ) {
        self.projectName = projectName
        self.icon = icon
        self.iconImage = iconImage
        self.tint = tint
        self.workspace = workspace
        self.rollup = rollup
        self.collapsed = collapsed
        self.showsTrunk = showsTrunk
        self.selected = selected
        self.hovering = hovering
        self.leadingPadding = leadingPadding
        self.onNewSession = onNewSession
        self.onToggleCollapse = onToggleCollapse
    }

    private var showsNewSession: Bool {
        onNewSession != nil && SidebarRowStyle.showsNewSession(hovering: hovering, selected: selected, always: geometry.alwaysShowsNewSession)
    }
    private var collapsedRollup: SidebarRollupStyle? { collapsed ? rollup.flatMap(SidebarRollupStyle.init) : nil }
    /// The workspace's state; nil at rest.
    var workspaceGlyph: SidebarModel.GlyphState? { workspace.map(\.displayGlyph).flatMap { $0 == .idle ? nil : $0 } }
    /// The words of the row: the workspace's own while it has a state, never its folder's (every root session shares it).
    private var content: SidebarRowContent {
        guard workspaceGlyph != nil, var content = workspace else { return SidebarRowContent(name: projectName, glyph: .idle, hasAgent: false) }
        content.name = projectName
        (content.branch, content.kind, content.sharedWorkspace, content.childrenRollup) = (nil, nil, false, nil)
        return content
    }

    /// The name's accessibility element; the same whether or not `+` shows. A collapsed header adds the rollup wording.
    var leaf: SidebarRowLeaf {
        SidebarRowLeaf(
            content: content, provider: nil, identifier: "project-header-\(projectName)", value: tint ?? "default",
            note: collapsedRollup?.wording
        )
    }

    public var body: some View {
        HStack(spacing: geometry.nameGap) {
            ProjectTile(icon: icon, tint: tint, image: iconImage, accessibilityID: "project-tile-\(projectName)")
                .sidebarAnchor(.tile)
            HStack(spacing: Spacing.xs) {
                HeaderTitleLine(
                    title: projectName, leaf: leaf, rollup: collapsedRollup, state: workspaceGlyph, showsAccessory: showsNewSession,
                    newSession: onNewSession != nil, showsEmptyMark: collapsed && collapsePlacement == .name
                ) {
                    nameCollapseControl
                } accessory: {
                    Button { onNewSession?() } label: {
                        Label { Text("New Session", bundle: #bundle) } icon: { SidebarAddIcon() }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .fixedSize()
                    .sidebarHoverCircle()
                    .help(Text("New session in \(projectName)", bundle: #bundle))
                    .accessibilityIdentifier("new-session-\(projectName)")
                }
                if collapsePlacement == .trailing { collapseControl }
            }
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, geometry.headerTrailingPadding)
        .padding(.vertical, geometry.headerVerticalPadding)
        .frame(maxWidth: .infinity, minHeight: geometry.headerMinHeight, alignment: .leading)
        .overlayPreferenceValue(SidebarLayoutAnchors.self) { anchors in
            if showsTrunk {
                GeometryReader { proxy in
                    // From the tile's bottom edge to the row's, whatever their heights.
                    if let tile = anchors[.tile].map({ proxy[$0] }) {
                        SidebarTrunkStub(projectLeading: leadingPadding, height: proxy.size.height - tile.maxY)
                            .frame(maxHeight: .infinity, alignment: .bottomLeading)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsNewSession)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: collapsed)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: workspaceGlyph)
        .accessibilityElement(children: .contain)
    }

    private var collapsePlacement: SidebarCollapsePlacement? {
        geometry.collapsePlacement.shown(canToggle: onToggleCollapse != nil, hovering: hovering, collapsed: collapsed)
    }

    /// The chevron after the name, drawn only while hovered, as a group header's. Collapsed, it stays in the tree unseen so
    /// a collapsed project can be opened by keyboard or VoiceOver.
    @ViewBuilder private var nameCollapseControl: some View {
        if collapsePlacement == .name {
            collapseControl
                .padding(.leading, Spacing.xs)
                .opacity(hovering ? 1 : 0)
                .transition(.opacity)
        }
    }

    private var collapseControl: some View {
        DisclosureToggle(
            collapsed: collapsed, besideRollup: collapsedRollup != nil,
            label: collapsed ? Text("Expand \(projectName)", bundle: #bundle) : Text("Collapse \(projectName)", bundle: #bundle),
            identifier: "project-collapse-\(projectName)", value: collapsed ? "collapsed" : "expanded",
            anchor: .collapse, action: onToggleCollapse
        )
    }
}

/// The `+` of a sidebar header, a project's and a group's: one size and colour, in a fixed square so that at the same
/// trailing padding (`headerTrailingPadding`) they share a column. Its button or menu is `.plain` (a borderless one adds
/// its own metrics).
public struct SidebarAddIcon: View {
    @Environment(\.sidebarGeometry) private var geometry
    @Environment(\.sidebarControlHovered) private var hovered

    public init() {}

    public var body: some View {
        Image(systemName: "plus")
            .font(.body)
            .foregroundStyle(hovered ? .primary : .secondary)
            .frame(width: geometry.glyph, height: geometry.glyph)
            .contentShape(Rectangle().inset(by: geometry.hoverCircleInset))
    }
}

extension EnvironmentValues {
    /// The pointer is over the sidebar control this symbol is in (`sidebarHoverCircle`).
    @Entry fileprivate var sidebarControlHovered = false
}

extension SidebarGeometry {
    /// How far the hover circle reaches past a control's `glyph` slot (negative: outside it); 0 on touch, which has none.
    fileprivate var hoverCircleInset: CGFloat { toggleTarget == nil ? min(0, (glyph - SidebarMetrics.hoverCircle) / 2) : 0 }
}

extension View {
    /// The ONE hover look of a control in a sidebar row (chevron, `+`, ↗): a circle behind it, as a tab's close button.
    /// Rows themselves draw nothing on hover but the controls they reveal. Pointer geometry only; takes no room.
    public func sidebarHoverCircle() -> some View { modifier(SidebarHoverCircle()) }
}

private struct SidebarHoverCircle: ViewModifier {
    @State private var isHovered = false
    @Environment(\.sidebarGeometry) private var geometry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let lit = isHovered && geometry.toggleTarget == nil
        content
            .environment(\.sidebarControlHovered, lit)
            .background {
                Circle().fill(.quaternary)
                    .frame(width: SidebarMetrics.hoverCircle, height: SidebarMetrics.hoverCircle)
                    .opacity(lit ? 1 : 0)
            }
            .onHover { isHovered = $0 }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: lit)
    }
}

/// Where the title line keeps room for its accessory (`+`), which is drawn over that room from outside the leaf.
private struct AccessorySlot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// A session's title line: the title, then `SidebarRowStyle.trailingItems`. The title is the leaf element (`leaf`).
private struct SessionTitleLine: View {
    let content: SidebarRowContent
    let title: String
    let weight: Font.Weight
    let leaf: SidebarRowLeaf
    var toggleChildren: (() -> Void)?
    var openParent: ((SessionID) -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: title)
                .fontWeight(weight)
                .lineLimit(1)
                .truncationMode(.tail)
                .sidebarAnchor(.title)
                .modifier(leaf)
            Spacer(minLength: 0)
            let items = SidebarRowStyle.trailingItems(content)
            if items.contains(.parentMarker), let parent = content.crossProjectParent {
                // From another project's session (#704): opens it, the tooltip says which.
                TrailingRowButton(
                    symbol: "arrow.up.right", weight: .regular, label: Text(verbatim: SidebarRowText.parentAction(parent)),
                    help: Text(verbatim: SidebarRowText.parentHelp(parent)), identifier: "session-parent-\(content.name)",
                    anchor: .parentMarker, action: { openParent?(parent.id) }
                )
                    .padding(.leading, Spacing.xs)
            }
            let rollup = items.contains(.childrenRollup) ? content.childrenRollup.flatMap(SidebarRollupStyle.init) : nil
            if let style = rollup {
                SidebarRollupBadge(style: style).padding(.leading, Spacing.s).transition(.opacity)
            }
            if items.contains(.childrenToggle) {
                // A parent's disclosure (#704): collapses or expands its children.
                DisclosureToggle(
                    collapsed: content.childrenCollapsed, besideRollup: rollup != nil,
                    label: content.childrenCollapsed
                        ? Text("Expand children", bundle: #bundle) : Text("Collapse children", bundle: #bundle),
                    identifier: "session-children-toggle-\(content.name)", value: nil, anchor: .childrenToggle,
                    action: toggleChildren
                )
                    .padding(.leading, Spacing.xs)
            }
        }
    }
}

/// A row's trailing disclosure chevron: a session's children (`session-children-toggle-<name>`), a touch project
/// header's sessions (`project-collapse-<name>`).
private struct DisclosureToggle: View {
    let collapsed: Bool
    /// A count precedes it: its slot is the chevron's own, so the two sit together.
    let besideRollup: Bool
    let label: Text
    let identifier: String
    let value: String?
    let anchor: SidebarLayoutPart
    let action: (() -> Void)?

    var body: some View {
        TrailingRowButton(
            symbol: collapsed ? "chevron.right" : "chevron.down", weight: .semibold, label: label, help: label,
            identifier: identifier, value: value, anchor: anchor, narrowSlot: besideRollup, action: action
        )
    }
}

/// A small symbol button at a row's trailing edge: the disclosure chevron, or the ↗ to a parent (`session-parent-<name>`).
private struct TrailingRowButton: View {
    let symbol: String
    let weight: Font.Weight
    let label: Text
    let help: Text
    let identifier: String
    var value: String?
    let anchor: SidebarLayoutPart
    /// On touch: the slot is the glyph's own width, the target reaches back over what precedes it.
    var narrowSlot = false
    let action: (() -> Void)?
    @Environment(\.sidebarGeometry) private var geometry

    var body: some View {
        if let target = geometry.toggleTarget {
            // A full-size target over a flat slot, so it adds no height to the row. Beside a count the slot is narrow
            // and the target reaches back over it (the count takes no taps).
            Color.clear
                .frame(width: narrowSlot ? geometry.glyph : target, height: 0)
                .overlay(alignment: .trailing) {
                    button(width: target, height: target, alignment: .trailing).frame(width: target, height: target)
                }
        } else {
            button(width: geometry.glyph, height: geometry.sessionLineHeight, alignment: .center)
        }
    }

    private func button(width: CGFloat, height: CGFloat?, alignment: Alignment) -> some View {
        Button { action?() } label: {
            TrailingRowSymbol(symbol: symbol, weight: weight)
                .frame(width: width, height: height, alignment: alignment)
                // The whole circle takes the pointer, also where it is wider than the slot.
                .contentShape(Rectangle().inset(by: geometry.hoverCircleInset))
        }
        .buttonStyle(.plain)
        .sidebarHoverCircle()
        .sidebarAnchor(anchor)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: value ?? ""), isEnabled: value != nil)
        .accessibilityIdentifier(identifier)
    }
}

private struct TrailingRowSymbol: View {
    let symbol: String
    let weight: Font.Weight
    @Environment(\.sidebarControlHovered) private var hovered

    var body: some View {
        Image(systemName: symbol).font(.caption.weight(weight)).foregroundStyle(hovered ? .primary : .secondary)
    }
}

/// A header's title line: the name (the leaf), the collapse chevron where it follows the name, room for `+` (only while hovered or selected, drawn in an overlay of the
/// line so it is never inside the leaf), then the collapsed rollup.
private struct HeaderTitleLine<Collapse: View, Accessory: View>: View {
    let title: String
    let leaf: SidebarRowLeaf
    let rollup: SidebarRollupStyle?
    /// The workspace's state, at the edge; nil at rest.
    let state: SidebarModel.GlyphState?
    let showsAccessory: Bool
    let newSession: Bool
    /// A collapsed header without a rollup still has something trailing: a dash.
    let showsEmptyMark: Bool
    @ViewBuilder var collapse: () -> Collapse
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: title)
                .fontWeight(.semibold)
                .lineLimit(1)
                .truncationMode(.tail)
                .sidebarAnchor(.title)
                .modifier(leaf)
            collapse()
            Spacer(minLength: 0)
            if newSession, showsAccessory {
                accessory()
                    .hidden()
                    .anchorPreference(key: AccessorySlot.self, value: .bounds) { $0 }
                    .padding(.leading, Spacing.s)
            }
            if let rollup {
                SidebarRollupBadge(style: rollup).padding(.leading, Spacing.s).transition(.opacity)
            } else if showsEmptyMark, state == nil {
                Text(verbatim: "–")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, Spacing.s)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
            if let state {
                StatusGlyph(state)
                    .sidebarAnchor(.glyph)
                    .padding(.leading, Spacing.s)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .overlayPreferenceValue(AccessorySlot.self) { slot in
            GeometryReader { proxy in
                if showsAccessory, let slot {
                    let rect = proxy[slot]
                    accessory()
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .transition(.opacity)
                }
            }
        }
    }
}

/// The pending approval: tool name, then Allow / Deny (beside it, or below it in a narrow row). Without a responder
/// (`respond` nil) the tool shows alone. The tool name is in the row's label, so hidden here. The Mac's drawn row hosts
/// it as it is (`SidebarSessionRowNSView`).
struct ApprovalPart: View {
    let tool: String
    let pending: PendingRequestSummary
    let inlineWidth: CGFloat
    let respond: ((PermissionDecision) -> Void)?

    var body: some View {
        ApprovalPartLayout(inlineWidth: inlineWidth, spacing: Spacing.xs) {
            Text(verbatim: tool)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(pending.detail.map { Text(verbatim: $0) } ?? Text(verbatim: tool))
                .sidebarAnchor(.approvalTool)
                .accessibilityHidden(true)
            if let respond {
                ApprovalButtons(summary: pending, respond: respond)
                    .sidebarAnchor(.approvalButtons)
            }
        }
    }
}

/// Tool then buttons on one line (buttons at the trailing edge, tool truncating) when at least `inlineWidth` wide;
/// else the buttons go below. Buttons always get their ideal size. Sizing decides on the proposed width and
/// placement on the bounds' width, the width actually given.
struct ApprovalPartLayout: Layout {
    let inlineWidth: CGFloat
    let spacing: CGFloat

    /// Inline at `width` (nil = unconstrained) of at least `inlineWidth`.
    nonisolated func isInline(width: CGFloat?) -> Bool { (width ?? .infinity) >= inlineWidth }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let tool = subviews.first else { return .zero }
        guard subviews.count > 1 else { return tool.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        let buttons = subviews[1].sizeThatFits(.unspecified)
        if isInline(width: proposal.width) {
            let toolWidth = proposal.width.map { max(0, $0 - buttons.width - spacing) }
            let toolSize = tool.sizeThatFits(ProposedViewSize(width: toolWidth, height: nil))
            return CGSize(
                width: proposal.width ?? toolSize.width + spacing + buttons.width,
                height: max(toolSize.height, buttons.height)
            )
        }
        let toolSize = tool.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(
            width: proposal.width ?? max(toolSize.width, buttons.width),
            height: toolSize.height + spacing + buttons.height
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let tool = subviews.first else { return }
        guard subviews.count > 1 else {
            tool.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
            return
        }
        let buttons = subviews[1].sizeThatFits(.unspecified)
        if isInline(width: bounds.width) {
            let toolProposal = ProposedViewSize(width: max(0, bounds.width - buttons.width - spacing), height: nil)
            tool.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: toolProposal)
            subviews[1].place(
                at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(buttons)
            )
        } else {
            let toolProposal = ProposedViewSize(width: bounds.width, height: nil)
            let toolSize = tool.sizeThatFits(toolProposal)
            tool.place(at: bounds.origin, proposal: toolProposal)
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + toolSize.height + spacing), proposal: ProposedViewSize(buttons)
            )
        }
    }
}

/// Makes the row's text block its one leaf element: combined label, the row's id and value, and the tooltip, all on
/// that element whatever controls the row shows. Only these read the clock, so the timeline re-applies them alone
/// (the block itself is `Content`, not re-evaluated per tick), and it ticks only while a turn works.
struct SidebarRowLeaf: ViewModifier, Equatable {
    let content: SidebarRowContent
    let provider: String?
    let identifier: String?
    let value: String?
    /// Extra words after the row's own (a collapsed header's "7 · 2 need you"), in the tooltip and the label.
    var note: String?

    func body(content view: Content) -> some View {
        TimelineView(ElapsedSchedule(content)) { context in
            let help = [SidebarRowText.help(content, provider: provider, now: context.date), note].compactMap { $0 }.joined(separator: "\n")
            let label = [SidebarRowText.accessibilityLabel(content, provider: provider, now: context.date), note]
                .compactMap { $0 }.joined(separator: ", ")
            view
                .accessibilityElement(children: .ignore)
                .modifier(RowHelp(text: help.isEmpty ? nil : help))
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityIdentifier(identifier ?? "", isEnabled: identifier != nil)
                .accessibilityValue(Text(verbatim: value ?? ""), isEnabled: value != nil)
                // An `.ignore` leaf is an AXGroup, whose value XCUITest reads as "": a leaf with a value (the header's
                // tint or "default", TintUITests) is static text, as the old combined header was.
                .accessibilityAddTraits(value != nil ? .isStaticText : [])
        }
    }
}

/// The row's tooltip on a session's gutter glyph, which sits outside the leaf (#589): the state is what one hovers.
private struct GlyphHelp: ViewModifier {
    let content: SidebarRowContent
    let provider: String?

    func body(content view: Content) -> some View {
        TimelineView(ElapsedSchedule(content)) { context in
            view.modifier(RowHelp(text: SidebarRowText.help(content, provider: provider, now: context.date)))
        }
    }
}

/// A tooltip only when there is text (an idle row has none).
private struct RowHelp: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text {
            content.help(Text(verbatim: text))
        } else {
            content
        }
    }
}

/// What follows the pointer while a session row is dragged: the state glyph and the title, nothing else (no tree
/// lines, no tooltips; the AppKit-backed spinner and the timeline-driven leaf draw nothing or a placeholder in a drag
/// preview, so the glyph stands still).
public struct SidebarSessionDragPreview: View {
    private let content: SidebarRowContent
    private let title: String
    @Environment(\.colorScheme) private var scheme

    public init(content: SidebarRowContent, title: String) {
        self.content = content
        self.title = title
    }

    public var body: some View {
        let style = SidebarRowStyle(content: content)
        let glyph = StatusGlyphStyle(state: content.displayGlyph, kind: content.kind)
        HStack(spacing: SidebarMetrics.nameGap) {
            if case .spinner = glyph.shape {
                Circle().trim(from: 0, to: 0.75)
                    .stroke(glyph.color(in: scheme), style: StrokeStyle(lineWidth: SidebarMetrics.spinnerLineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(SidebarMetrics.spinnerLineWidth / 2)
                    .frame(width: SidebarMetrics.glyph, height: SidebarMetrics.glyph)
            } else {
                StatusGlyph(content.displayGlyph, kind: content.kind, reservesSpace: true)
            }
            Text(verbatim: title)
                .fontWeight(style.titleWeight)
                .lineLimit(1)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, SidebarMetrics.sessionRowVerticalPadding)
        // Its own size: a drag preview is proposed next to nothing, which squeezes a truncating title to zero width.
        .fixedSize()
        // A Mac view: its sizes are `SidebarMetrics`.
        .environment(\.sidebarGeometry, .mac)
    }
}

#if os(macOS)
import AppKit

/// A SwiftUI view drawn once into an image, for a drag preview: SwiftUI's own preview renderer dropped text and symbols
/// (only plain shapes showed), so the preview is a bitmap of a hosted view, which draws as it does on screen.
@MainActor public enum SidebarDragImage {
    public static func render<V: View>(_ view: V, appearance: NSAppearance? = nil) -> NSImage? {
        let host = NSHostingView(rootView: view)
        host.appearance = appearance
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return nil }
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }
}
#endif
