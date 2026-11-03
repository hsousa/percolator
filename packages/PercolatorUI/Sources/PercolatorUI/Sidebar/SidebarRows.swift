import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A sidebar session row: title (tail-truncated, bold when unread), build/test queue chip, running-tasks capsule, state glyph; subtitle of
/// provider mark, live branch and `+a −d`/`clean`; and, while an approval waits, the tool with Allow / Deny. No state
/// wording in the row: the state and the turn's elapsed time are in the tooltip and the accessibility label.
///
/// The row fills the List row's width (so does its selection); only its content is inset by `leadingInset`, which
/// lines the title up with the project name (`SidebarMetrics.sessionTextInset`). The host clears the List's own
/// leading inset for both header and session rows so the two agree.
///
/// Accessibility: the text block (title, subtitle, state) is always one leaf element with the combined label and
/// `rowID` (given here, so the host never puts it on a wrapper); Allow / Deny are separate elements beside it.
public struct SidebarSessionRowView: View {
    private let content: SidebarRowContent
    private let providerBadge: ProviderBadge.Label?
    private let selected: Bool
    private let leadingInset: CGFloat
    private let rowID: String?
    private let respond: ((PermissionDecision) -> Void)?
    @Environment(\.appearsActive) private var appearsActive

    public init(
        content: SidebarRowContent, providerBadge: ProviderBadge.Label? = nil, selected: Bool,
        leadingInset: CGFloat = SidebarMetrics.sessionTextInset, rowID: String? = nil,
        respond: ((PermissionDecision) -> Void)? = nil
    ) {
        self.content = content
        self.providerBadge = providerBadge
        self.selected = selected
        self.leadingInset = leadingInset
        self.rowID = rowID
        self.respond = respond
    }

    public init(
        row: SidebarModel.Row, fallbackBranch: String? = nil, providerBadge: ProviderBadge.Label? = nil, selected: Bool,
        leadingInset: CGFloat = SidebarMetrics.sessionTextInset, rowID: String? = nil,
        respond: ((PermissionDecision) -> Void)? = nil
    ) {
        self.init(
            content: SidebarRowContent(row: row, fallbackBranch: fallbackBranch), providerBadge: providerBadge,
            selected: selected, leadingInset: leadingInset, rowID: rowID, respond: respond
        )
    }

    /// The text block's accessibility element; the same whether or not Allow / Deny show.
    var leaf: SidebarRowLeaf { SidebarRowLeaf(content: content, provider: providerBadge?.name, identifier: rowID, value: nil) }

    public var body: some View {
        let style = SidebarRowStyle(content: content)
        SidebarRowLines(
            content: content, title: content.name, titleWeight: style.titleWeight, providerBadge: providerBadge,
            selected: emphasized, showsDetails: true,
            approvalInlineWidth: SidebarMetrics.approvalWrapWidth - leadingInset - SidebarMetrics.headerHorizontalPadding,
            leaf: leaf,
            respond: respond
        )
        .padding(.leading, leadingInset)
        .padding(.trailing, SidebarMetrics.headerHorizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.backgroundProminence, emphasized ? .increased : .standard)
        .accessibilityElement(children: .contain)
    }

    /// Selected on the accent fill of `SidebarSelectionBackground` (drawn only while the window is active), so the
    /// text inverts with it as the List's own highlight would have made it.
    private var emphasized: Bool { selected && appearsActive }
}

/// A project's header. Full (its home is alive): the tile centred against two lines, the project name with the home's
/// glyph, then the home's subtitle and approval part, as a session row. Minimal (no home, or a home never used): tile
/// and name. The tile is the same size in both, so the name never moves; `+` (new session) shows while hovered or
/// selected. Selected = the home is selected. The text block is the leaf element `project-header-<name>` (value = tint
/// or `default`); `+` (`new-session-<name>`) and Allow / Deny are separate elements beside it.
public struct SidebarProjectHeaderView: View {
    private let projectName: String
    private let icon: ProjectIcon
    private let iconImage: ProjectTileImage?
    private let tint: String?
    private let home: SidebarRowContent?
    private let providerBadge: ProviderBadge.Label?
    private let selected: Bool
    private let hovering: Bool
    private let onNewSession: () -> Void
    private let respond: ((PermissionDecision) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive

    public init(
        projectName: String, icon: ProjectIcon, iconImage: ProjectTileImage? = nil, tint: String?, home: SidebarRowContent?,
        providerBadge: ProviderBadge.Label? = nil, selected: Bool, hovering: Bool,
        onNewSession: @escaping () -> Void, respond: ((PermissionDecision) -> Void)? = nil
    ) {
        self.projectName = projectName
        self.icon = icon
        self.iconImage = iconImage
        self.tint = tint
        self.home = home
        self.providerBadge = providerBadge
        self.selected = selected
        self.hovering = hovering
        self.onNewSession = onNewSession
        self.respond = respond
    }

    public init(
        projectName: String, icon: ProjectIcon, iconImage: ProjectTileImage? = nil, tint: String?, home: SidebarModel.Row?, fallbackBranch: String? = nil,
        providerBadge: ProviderBadge.Label? = nil, selected: Bool, hovering: Bool,
        onNewSession: @escaping () -> Void, respond: ((PermissionDecision) -> Void)? = nil
    ) {
        self.init(
            projectName: projectName, icon: icon, iconImage: iconImage, tint: tint,
            home: home.map { SidebarRowContent(row: $0, fallbackBranch: fallbackBranch) }, providerBadge: providerBadge,
            selected: selected, hovering: hovering, onNewSession: onNewSession, respond: respond
        )
    }

    private var isFull: Bool { home?.isAlive ?? false }
    private var showsNewSession: Bool { SidebarRowStyle.showsNewSession(hovering: hovering, selected: selected) }

    /// The home's content under the project's name; a bare name while the header is minimal.
    private var content: SidebarRowContent {
        guard isFull, var content = home else { return SidebarRowContent(name: projectName, glyph: .idle, hasAgent: false) }
        content.name = projectName
        return content
    }

    /// The text block's accessibility element; the same whether or not `+` or Allow / Deny show.
    var leaf: SidebarRowLeaf {
        SidebarRowLeaf(
            content: content, provider: isFull ? providerBadge?.name : nil, identifier: "project-header-\(projectName)",
            value: tint ?? "default"
        )
    }

    public var body: some View {
        // One chain for both modes, so a home coming alive animates in place instead of replacing the header.
        let content = content
        HStack(alignment: .sidebarTwoLines, spacing: Spacing.m) {
            ProjectTile(
                icon: icon, tint: tint, selected: emphasized, image: iconImage, accessibilityID: "project-tile-\(projectName)"
            )
                .sidebarAnchor(.tile)
            SidebarRowLines(
                content: content, title: projectName, titleWeight: .semibold, providerBadge: providerBadge,
                selected: emphasized, showsDetails: isFull,
                approvalInlineWidth: SidebarMetrics.approvalWrapWidth - SidebarMetrics.sessionTextInset
                    - SidebarMetrics.headerHorizontalPadding,
                leaf: leaf,
                showsAccessory: showsNewSession,
                respond: respond
            ) {
                Button { onNewSession() } label: {
                    Label { Text("New Session", bundle: #bundle) } icon: { Image(systemName: "plus") }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .fixedSize()
                .help(Text("New session in \(projectName)", bundle: #bundle))
                .accessibilityIdentifier("new-session-\(projectName)")
            }
        }
        .padding(.horizontal, SidebarMetrics.headerHorizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsNewSession)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: isFull)
        .environment(\.backgroundProminence, emphasized ? .increased : .standard)
        .accessibilityElement(children: .contain)
    }

    /// Selected on the accent fill (`SidebarSelectionBackground`), which only an active window shows.
    private var emphasized: Bool { selected && appearsActive }
}

extension VerticalAlignment {
    /// The middle of a header's two text lines (title and subtitle), which the tile centres on; elsewhere the centre.
    private enum SidebarTwoLines: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }
    static let sidebarTwoLines = VerticalAlignment(SidebarTwoLines.self)
}

/// Where the title line keeps room for its accessory (`+`), which is drawn over that room from outside the leaf.
private struct AccessorySlot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// A row's text block: title line, then (with `showsDetails`) subtitle and approval part. The title line and subtitle
/// are the leaf element (`leaf`); the accessory (shown with `showsAccessory`) and the approval buttons sit beside it in
/// the accessibility tree. The accessory keeps its place in the title line (a hidden copy reserves the room) but is
/// drawn in an overlay of the leaf, so it is never inside the leaf.
private struct SidebarRowLines<Accessory: View>: View {
    let content: SidebarRowContent
    let title: String
    let titleWeight: Font.Weight
    let providerBadge: ProviderBadge.Label?
    let selected: Bool
    let showsDetails: Bool
    let approvalInlineWidth: CGFloat
    let leaf: SidebarRowLeaf
    var showsAccessory = false
    let respond: ((PermissionDecision) -> Void)?
    @ViewBuilder var accessory: () -> Accessory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var git: SidebarRowText.Git? {
        showsDetails ? SidebarRowText.git(content.git, fallbackBranch: content.fallbackBranch) : nil
    }
    private var subtitleProvider: ProviderBadge.Label? { showsDetails ? providerBadge : nil }
    private var subtitleAccount: SidebarAccountBadge? { showsDetails ? content.account : nil }
    private var approvalTool: String? { showsDetails ? SidebarRowText.approvalTool(content.pending) : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: SidebarMetrics.lineSpacing) {
            VStack(alignment: .leading, spacing: SidebarMetrics.lineSpacing) {
                titleLine
                if SidebarRowText.showsSubtitle(content, provider: providerBadge, showsDetails: showsDetails) {
                    SidebarSubtitle(
                        git: git, provider: subtitleProvider, account: subtitleAccount, shared: content.sharedWorkspace,
                        selected: selected
                    )
                        .sidebarAnchor(.subtitle)
                        .transition(.opacity)
                }
            }
            .modifier(leaf)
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
            .alignmentGuide(.sidebarTwoLines) { $0[VerticalAlignment.center] }
            if let tool = approvalTool, let pending = content.pending {
                ApprovalPart(tool: tool, pending: pending, inlineWidth: approvalInlineWidth, respond: respond)
                    .transition(.opacity)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: approvalTool)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsDetails)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: content.runningTasks)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: content.slot)
    }

    private var titleLine: some View {
        HStack(spacing: Spacing.s) {
            Text(verbatim: title)
                .fontWeight(titleWeight)
                .lineLimit(1)
                .truncationMode(.tail)
                .sidebarAnchor(.title)
            Spacer(minLength: 0)
            if showsAccessory {
                accessory()
                    .hidden()
                    .anchorPreference(key: AccessorySlot.self, value: .bounds) { $0 }
            }
            if showsDetails, let slot = content.slot {
                SlotChip(status: slot)
                    .fixedSize()
                    .transition(.opacity.combined(with: .scale))
            }
            if showsDetails, let tasks = RunningTasksPresentation(count: content.runningTasks) {
                RunningTasksCapsule(presentation: tasks)
                    .fixedSize()
                    .transition(.opacity.combined(with: .scale))
            }
            if showsDetails {
                StatusGlyph(content.glyph, selected: selected)
                    .sidebarAnchor(.glyph)
            }
        }
    }
}

extension SidebarRowLines where Accessory == EmptyView {
    init(
        content: SidebarRowContent, title: String, titleWeight: Font.Weight, providerBadge: ProviderBadge.Label?,
        selected: Bool, showsDetails: Bool, approvalInlineWidth: CGFloat, leaf: SidebarRowLeaf,
        respond: ((PermissionDecision) -> Void)?
    ) {
        self.init(
            content: content, title: title, titleWeight: titleWeight, providerBadge: providerBadge, selected: selected,
            showsDetails: showsDetails, approvalInlineWidth: approvalInlineWidth, leaf: leaf, respond: respond
        ) { EmptyView() }
    }
}

/// Provider mark, account (when worth naming), branch (middle-truncated first when narrow), ↑/↓, `+a −d` (white on a
/// selected row), `n files` or `clean`.
private struct SidebarSubtitle: View {
    let git: SidebarRowText.Git?
    let provider: ProviderBadge.Label?
    let account: SidebarAccountBadge?
    let shared: Bool
    let selected: Bool

    var body: some View {
        HStack(spacing: Spacing.xs) {
            if let provider {
                ProviderMark(icon: provider.icon, monochrome: selected)
                    .help(Text("Provider: \(provider.name)", bundle: #bundle))
            }
            if let account {
                HStack(spacing: 2) {
                    Image(systemName: account.needsAttention ? "exclamationmark.triangle.fill" : "person.crop.circle")
                        .foregroundStyle(account.needsAttention && !selected ? AnyShapeStyle(Color.statusWaiting) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                    Text(verbatim: account.label)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .layoutPriority(-1)
                .help(Text(verbatim: SidebarRowText.accountHelp(account)))
            }
            if let git {
                if let branch = git.branch {
                    Text(verbatim: branch)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let ahead = git.ahead { Text(verbatim: ahead).fixedSize() }
                if let behind = git.behind { Text(verbatim: behind).fixedSize() }
                if let added = git.added, let removed = git.removed {
                    let tone = SidebarRowText.diffTone(selected: selected)
                    Text(verbatim: added).foregroundStyle(tone.added).fixedSize()
                    Text(verbatim: removed).foregroundStyle(tone.removed).fixedSize()
                } else if let files = git.files {
                    Text(verbatim: files).fixedSize()
                } else if git.isClean {
                    Text("clean", bundle: #bundle).fixedSize()
                }
            }
            if shared {
                Spacer(minLength: 0)
                Image(systemName: "square.on.square")
                    .help(Text(verbatim: SidebarRowText.sharedFolderText))
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The pending approval: tool name, then Allow / Deny (beside it, or below it in a narrow row). Without a responder
/// (`respond` nil) the tool shows alone. The tool name is in the row's label, so hidden here.
private struct ApprovalPart: View {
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

    func body(content view: Content) -> some View {
        TimelineView(ElapsedSchedule(ticking: ElapsedSchedule.ticks(content))) { context in
            view
                .accessibilityElement(children: .ignore)
                .modifier(RowHelp(text: SidebarRowText.help(content, now: context.date)))
                .accessibilityLabel(Text(verbatim: SidebarRowText.accessibilityLabel(content, provider: provider, now: context.date)))
                .accessibilityIdentifier(identifier ?? "", isEnabled: identifier != nil)
                .accessibilityValue(Text(verbatim: value ?? ""), isEnabled: value != nil)
                // An `.ignore` leaf is an AXGroup, whose value XCUITest reads as "": a leaf with a value (the header's
                // tint or "default", TintUITests) is static text, as the old combined header was.
                .accessibilityAddTraits(value != nil ? .isStaticText : [])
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
