#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The sidebar's alignment rule, measured: a session's title starts where its project's name does, in both header
/// modes, and narrow rows truncate text but never the glyph or the approval buttons.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SidebarRowsLayoutTests {
    private let long = "a-very-long-session-title-that-cannot-possibly-fit-in-a-narrow-sidebar"

    private func content(
        _ name: String = "fix-login", glyph: SidebarModel.GlyphState = .working, tasks: Int = 0,
        pending: PendingRequestSummary? = nil, hasAgent: Bool = true
    ) -> SidebarRowContent {
        SidebarRowContent(
            name: name, glyph: glyph, runningTasks: tasks, pending: pending,
            git: GitSummary(branch: "feature/a-branch-name", additions: 10, deletions: 2), hasAgent: hasAgent
        )
    }

    private func header(collapsed: Bool = false, rollup: SidebarModel.Rollup? = nil, hovering: Bool = false) -> SidebarProjectHeaderView {
        SidebarProjectHeaderView(
            projectName: "percolator", icon: .default, tint: "#1C7ED6", rollup: rollup, collapsed: collapsed, showsTrunk: true,
            selected: false, hovering: hovering, onNewSession: {}, onToggleCollapse: {}
        )
    }

    /// #894: a header's name starts one `nameGap` after its tile; a session's title one `nameGap` after its glyph, which sits
    /// `sessionGlyphIndent` from the tile's leading edge.
    @Test func theNameAndTheSessionTitleStartWhereTheMetricsSayInEveryHeaderState() throws {
        let row = try frames(SidebarSessionRowView(content: content()), width: 300)
        let title = try #require(row[.title])
        #expect(abs(title.minX - SidebarMetrics.sessionTextInset) < 0.5, "row title \(title)")

        let nameInset = SidebarMetrics.nameInset(projectLeading: SidebarMetrics.headerHorizontalPadding)
        let rollup = SidebarModel.Rollup(count: 7, needYou: 2, worst: .question)
        for header in [header(), header(hovering: true), header(collapsed: true, rollup: rollup)] {
            let parts = try frames(header, width: 300)
            let name = try #require(parts[.title])
            #expect(abs(name.minX - nameInset) < 0.5, "header name \(name)")
            #expect(parts[.tile]?.width == SidebarMetrics.tile && parts[.tile]?.height == SidebarMetrics.tile)
        }
    }

    /// #1635: the workspace's state is the last thing on the project's line, with or without the collapsed count and `+`,
    /// and moves neither the name nor the row's height.
    @Test func aWorkspacesStateSitsAtTheHeadersTrailingEdge() throws {
        let rollup = SidebarModel.Rollup(count: 7, needYou: 2, worst: .question)
        func header(_ glyph: SidebarModel.GlyphState, collapsed: Bool = false, hovering: Bool = false) -> SidebarProjectHeaderView {
            SidebarProjectHeaderView(
                projectName: "percolator", icon: .default, tint: nil, workspace: content(glyph: glyph), rollup: rollup,
                collapsed: collapsed, selected: false, hovering: hovering, onNewSession: {}, onToggleCollapse: {}
            )
        }
        let resting = try frames(header(.idle), width: 300)
        #expect(resting[.glyph] == nil)
        for header in [header(.waitingApproval), header(.waitingApproval, hovering: true), header(.waitingApproval, collapsed: true)] {
            let parts = try frames(header, width: 300)
            let glyph = try #require(parts[.glyph]), name = try #require(parts[.title])
            #expect(abs(glyph.maxX - (300 - SidebarGeometry.mac.headerTrailingPadding)) < 0.5, "glyph \(glyph)")
            #expect(name.minX == resting[.title]?.minX && abs(glyph.midY - name.midY) < 1, "glyph \(glyph) name \(name)")
        }
    }

    /// A session row is one line: its glyph is centred on the title line, the row is the row floor tall, and the title's x
    /// holds at every sidebar width.
    @Test(arguments: [220.0, 260.0, 400.0])
    func aSessionRowIsOneLineWithItsGlyphOnTheTitleLine(width: Double) throws {
        for projectLeading in [SidebarMetrics.memberProjectLeading, SidebarMetrics.topLevelProjectLeading] {
            let inset = SidebarMetrics.sessionTextInset(projectLeading: projectLeading)
            let row = try frames(SidebarSessionRowView(content: content(), leadingInset: inset), width: width)
            let glyph = try #require(row[.glyph])
            let title = try #require(row[.title])
            #expect(abs(glyph.midX - SidebarMetrics.gutterCentre(textInset: inset)) < 0.5, "\(width) glyph \(glyph)")
            #expect(abs(title.minX - glyph.maxX - SidebarMetrics.nameGap) < 0.5, "glyph \(glyph) title \(title)")
            #expect(abs(glyph.midY - SidebarMetrics.sessionElbowY) < 1, "glyph \(glyph)")
            #expect(abs(title.midY - SidebarMetrics.sessionElbowY) < 1, "title \(title)")
        }
    }

    /// #704: a child's glyph sits one `childIndent` further in; the hierarchy's trailing items (↗ marker, collapsed rollup,
    /// disclosure) and every tree-line variant leave the title line where it was.
    @Test func hierarchyRowsKeepTheirTitleLineAndStepInByTheChildIndent() throws {
        let rollup = SidebarModel.Rollup(count: 3, needYou: 1, worst: .failed)
        let variants: [(SidebarRowContent, SidebarTreeNesting, Bool, Bool)] = [
            (SidebarRowContent(name: "epic", glyph: .idle, childrenRollup: rollup, childrenCollapsed: true), .top, false, false),
            (SidebarRowContent(name: "epic", glyph: .idle, childrenRollup: rollup), .parent, true, false),
            (SidebarRowContent(name: "fix", glyph: .done), .child(trunkContinues: true), false, true),
            (SidebarRowContent(name: "fix", glyph: .failed, crossProjectParent: Self.epic), .child(trunkContinues: false), true, true),
        ]
        for (content, nesting, isLast, nested) in variants {
            let leading = SidebarMetrics.topLevelProjectLeading
            let inset = nested
                ? SidebarMetrics.childTextInset(projectLeading: leading) : SidebarMetrics.sessionTextInset(projectLeading: leading)
            let tree = SidebarTreePosition(projectLeading: leading, isLast: isLast, nesting: nesting)
            let row = try frames(
                SidebarSessionRowView(content: content, leadingInset: inset, tree: tree, toggleChildren: {}), width: 300
            )
            let glyph = try #require(row[.glyph])
            let title = try #require(row[.title])
            #expect(abs(glyph.midX - SidebarMetrics.gutterCentre(textInset: inset)) < 0.5, "\(content.name) glyph \(glyph)")
            #expect(abs(title.midY - SidebarMetrics.sessionElbowY) < 1, "\(content.name) title \(title)")
        }
    }

    private static let epic = SidebarModel.CrossProjectParent(id: SessionID(host: HostID(rawValue: "h"), local: "epic"), name: "epic")

    /// The ↗ to a parent in another project sits where a parent's disclosure does, and leaves the row's height alone.
    @Test(arguments: [SidebarGeometry.mac, .touch(scale: 1)])
    func theParentMarkerTakesTheDisclosuresPlace(geometry: SidebarGeometry) throws {
        let child = SidebarRowContent(name: "fix", glyph: .idle, crossProjectParent: Self.epic)
        let parent = SidebarRowContent(name: "fix", glyph: .idle, childrenRollup: SidebarModel.Rollup(count: 1, needYou: 0, worst: nil))
        let marker = try #require(
            try frames(SidebarSessionRowView(content: child).environment(\.sidebarGeometry, geometry), width: 300)[.parentMarker])
        let toggle = try #require(
            try frames(SidebarSessionRowView(content: parent).environment(\.sidebarGeometry, geometry), width: 300)[.childrenToggle])
        #expect(marker == toggle)
        if let target = geometry.toggleTarget { #expect(marker.width >= target && marker.height >= target) }
        func height(_ content: SidebarRowContent) -> CGFloat {
            fittingSize(SidebarSessionRowView(content: content).environment(\.sidebarGeometry, geometry).frame(width: 300)).height
        }
        #expect(height(child) == height(SidebarRowContent(name: "fix", glyph: .idle)))
    }

    /// The elbow shape draws every nesting (a child's rounded └ included) without changing the row's bounds.
    @Test func everyNestingDrawsItsLines() {
        let rect = CGRect(x: 0, y: 0, width: 300, height: SidebarMetrics.sessionRowHeight)
        for nesting in [SidebarTreeNesting.top, .parent, .child(trunkContinues: true), .child(trunkContinues: false)] {
            for isLast in [false, true] {
                let path = SidebarTreeElbow(
                    projectLeading: 0, isLast: isLast, elbowY: SidebarMetrics.sessionElbowY, nesting: nesting
                ).path(in: rect)
                #expect(!path.isEmpty, "\(nesting) \(isLast)")
            }
        }
    }

    /// The tree line is a background: a row with one lays out exactly as one without, from the model's row.
    @Test func aTreeLineChangesNoFrame() throws {
        let host = HostID(rawValue: "h")
        let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: "/p", isGitRepository: false)
        let session = Session(
            id: SessionID(host: host, local: "s"), projectID: project.id, name: "fix-login", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        let row = try #require(SidebarModel(projects: [project], sessions: [session]).sections.first?.rows.first)
        let plain = try frames(SidebarSessionRowView(row: row), width: 300)
        for isLast in [false, true] {
            let tree = SidebarTreePosition(projectLeading: SidebarMetrics.headerHorizontalPadding, isLast: isLast)
            let treed = try frames(SidebarSessionRowView(row: row, tree: tree), width: 300)
            #expect(treed[.title] == plain[.title] && treed[.glyph] == plain[.glyph])
        }
    }

    @Test func aSessionRowIsAtLeastTheRowFloorTall() throws {
        let size = fittingSize(SidebarSessionRowView(content: content()).frame(width: 300))
        #expect(size.height >= SidebarMetrics.sessionRowHeight - 0.5, "\(size)")
        #expect(size.height <= SidebarMetrics.sessionRowHeight + 0.5, "one line, nothing taller: \(size)")
    }

    /// #924: build and task activity is the leading glyph, so a busy row draws nothing at its trailing edge and the title
    /// is as wide as an idle row's.
    @Test func aBusyRowDrawsNoTrailingIcons() throws {
        var busy = content(glyph: .idle, tasks: 2)
        busy.slot = try SidebarRowStyleTests.runningSlot()
        busy.kind = .worktree
        var quiet = content(glyph: .idle)
        quiet.kind = .worktree
        let busyParts = try frames(SidebarSessionRowView(content: busy), width: 300)
        let quietParts = try frames(SidebarSessionRowView(content: quiet), width: 300)
        #expect(busyParts[.title] == quietParts[.title] && busyParts[.glyph] == quietParts[.glyph])
    }

    /// An idle session (its kind in the gutter, or no kind and nothing drawn) keeps its glyph's square: the title never
    /// moves left.
    @Test(arguments: [SidebarModel.Kind.root, .worktree, nil])
    func anIdleSessionKeepsTheGutter(kind: SidebarModel.Kind?) throws {
        var row = content(glyph: .idle)
        row.kind = kind
        let parts = try frames(SidebarSessionRowView(content: row), width: 300)
        let glyph = try #require(parts[.glyph]), title = try #require(parts[.title])
        #expect(abs(title.minX - SidebarMetrics.sessionTextInset) < 0.5, "title \(title)")
        #expect(abs(glyph.midX - SidebarMetrics.gutterCentre(textInset: SidebarMetrics.sessionTextInset)) < 0.5, "glyph \(glyph)")
        #expect(glyph.width == SidebarMetrics.glyph, "glyph \(glyph)")
    }

    /// The header's `+` keeps its room whether hovered or not; the collapsed rollup trails the name.
    @Test func aCollapsedHeaderKeepsTheNameInPlaceAndTheChevronFollowsIt() throws {
        let rollup = SidebarModel.Rollup(count: 3, needYou: 1, worst: .failed)
        let open = try frames(header(hovering: true), width: 300)
        let closed = try frames(header(collapsed: true, rollup: rollup, hovering: true), width: 300)
        #expect(open[.title]?.minX == closed[.title]?.minX)
        for parts in [open, closed] {
            let chevron = try #require(parts[.collapse]), name = try #require(parts[.title])
            #expect(abs(chevron.minX - name.maxX - Spacing.xs) < 1 && abs(chevron.midY - name.midY) < 1, "chevron \(chevron) name \(name)")
        }
        #expect(try frames(header(hovering: false), width: 300)[.collapse] == nil, "an open header's chevron shows on hover only")
        let resting = try frames(header(collapsed: true, rollup: rollup, hovering: false), width: 300)
        #expect(resting[.collapse] != nil, "a collapsed header always offers its chevron")
    }

    @Test func aNarrowRowTruncatesItsTitleButNotTheGlyphOrTheButtons() throws {
        let pending = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash", count: 2)
        let view = SidebarSessionRowView(
            content: content(long, glyph: .waitingApproval, tasks: 3, pending: pending), respond: { _ in }
        )
        let narrow = try frames(view, width: 200)
        let title = try #require(narrow[.title])
        let glyph = try #require(narrow[.glyph])
        let buttons = try #require(narrow[.approvalButtons])
        let idealGlyph = fittingSize(StatusGlyph(.waitingApproval))
        let idealButtons = fittingSize(ApprovalButtons(summary: pending) { _ in })
        let idealTitle = fittingSize(Text(verbatim: long))
        #expect(title.width < idealTitle.width, "title \(title) should truncate (ideal \(idealTitle))")
        // Within a pixel: the hosting view rounds frames to the backing scale, `sizeThatFits` doesn't.
        #expect(abs(glyph.width - idealGlyph.width) < 1 && abs(glyph.height - idealGlyph.height) < 1, "\(glyph) vs \(idealGlyph)")
        #expect(abs(buttons.width - idealButtons.width) < 1, "\(buttons) vs \(idealButtons)")
        #expect(glyph.minX >= 0 && glyph.maxX < title.minX, "glyph \(glyph) stays in the gutter")
        #expect(buttons.maxX <= 200 + 0.5, "buttons \(buttons)")
        // Under 220pt the buttons go below the tool name; wider, beside it.
        let tool = try #require(narrow[.approvalTool])
        #expect(buttons.minY >= tool.maxY - 0.5, "narrow: buttons \(buttons) below tool \(tool)")
        let wide = try frames(view, width: 400)
        let wideTool = try #require(wide[.approvalTool])
        let wideButtons = try #require(wide[.approvalButtons])
        #expect(wideButtons.minX >= wideTool.maxX - 0.5 && wideButtons.minY < wideTool.maxY, "wide: \(wideButtons) beside \(wideTool)")
    }

    /// Height and placement agree on either side of the wrap width: below at 219pt, beside at 220 and 221.
    @Test(arguments: [219.0, 220.0, 221.0])
    func approvalButtonsWrapExactlyAtTheWrapWidth(width: Double) throws {
        let pending = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash")
        let view = SidebarSessionRowView(content: content(glyph: .waitingApproval, pending: pending), respond: { _ in })
        let parts = try frames(view, width: width)
        let tool = try #require(parts[.approvalTool])
        let buttons = try #require(parts[.approvalButtons])
        if width < SidebarMetrics.approvalWrapWidth {
            #expect(buttons.minY >= tool.maxY - 0.5, "\(width): buttons \(buttons) below tool \(tool)")
        } else {
            #expect(buttons.minX >= tool.maxX - 0.5 && buttons.minY < tool.maxY, "\(width): buttons \(buttons) beside \(tool)")
        }
        #expect(buttons.maxX <= width + 0.5)
    }

    @Test func noApprovalPartForAQuestionOrWithoutAResponder() throws {
        let question = PendingRequestSummary(requestID: "q", kind: .question, tool: "AskUserQuestion")
        let asking = try frames(
            SidebarSessionRowView(content: content(glyph: .waitingQuestion, pending: question), respond: { _ in }),
            width: 300
        )
        #expect(asking[.approvalButtons] == nil && asking[.glyph] != nil)
        let approval = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash")
        let noResponder = try frames(
            SidebarSessionRowView(content: content(glyph: .waitingApproval, pending: approval)),
            width: 300
        )
        #expect(noResponder[.approvalButtons] == nil && noResponder[.approvalTool] != nil)
    }

    // MARK: Harness

    private func fittingSize<V: View>(_ view: V) -> CGSize {
        NSHostingController(rootView: view.fixedSize()).sizeThatFits(in: CGSize(width: 10_000, height: 10_000))
    }

    /// The drag preview is the glyph and the title only, for a working row (still arc) and a resting one.
    @Test func theSessionDragPreviewLaysOutTheGlyphAndTheTitle() {
        for glyph in [SidebarModel.GlyphState.working, .idle] {
            let content = SidebarRowContent(name: "a session title", glyph: glyph)
            let host = NSHostingView(rootView: SidebarSessionDragPreview(content: content, title: content.name))
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width > SidebarMetrics.glyph + SidebarMetrics.nameGap)
            #expect(host.fittingSize.height >= SidebarMetrics.sessionLineHeight)
        }
    }

    /// The drag image holds the title's pixels, not only the glyph's: ink right of the glyph column.
    @Test func theDragImageDrawsTheTitleToo() throws {
        let content = SidebarRowContent(name: "a session title", glyph: .idle)
        let image = try #require(SidebarDragImage.render(SidebarSessionDragPreview(content: content, title: content.name), appearance: NSAppearance(named: .aqua)))
        let rep = try #require(image.representations.first as? NSBitmapImageRep)
        let glyphEdge = Int((Spacing.m + SidebarMetrics.glyph + SidebarMetrics.nameGap + 2) * Double(rep.pixelsWide) / image.size.width)
        var ink = 0
        for x in glyphEdge..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { ink += 1 }
        }
        #expect(ink > 50)
    }

    /// The parts' frames in the hosting view's coordinates after laying `view` out `width` wide.
    private func frames<V: View>(_ view: V, width: Double) throws -> [SidebarLayoutPart: CGRect] {
        let box = PartFramesBox()
        let root = view
            .frame(width: width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .overlayPreferenceValue(SidebarLayoutAnchors.self) { anchors in
                GeometryReader { proxy in
                    Color.clear.preference(key: PartFramesKey.self, value: anchors.mapValues { proxy[$0] })
                }
            }
            .onPreferenceChange(PartFramesKey.self) { box.frames = $0 }
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        return try #require(box.frames)
    }
}

@MainActor private final class PartFramesBox { var frames: [SidebarLayoutPart: CGRect]? }

private struct PartFramesKey: PreferenceKey {
    static let defaultValue: [SidebarLayoutPart: CGRect]? = nil
    static func reduce(value: inout [SidebarLayoutPart: CGRect]?, nextValue: () -> [SidebarLayoutPart: CGRect]?) {
        value = value ?? nextValue()
    }
}
#endif
