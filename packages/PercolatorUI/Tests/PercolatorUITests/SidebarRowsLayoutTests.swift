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

    private func header(home: SidebarRowContent?) -> SidebarProjectHeaderView {
        SidebarProjectHeaderView(
            projectName: "percolator", icon: .default, tint: "#1C7ED6", home: home, selected: false, hovering: false,
            onNewSession: {}, respond: { _ in }
        )
    }

    @Test func sessionTitleLinesUpWithTheProjectNameInBothHeaderModes() throws {
        let row = try frames(SidebarSessionRowView(content: content(), respond: { _ in }), width: 300)
        let title = try #require(row[.title])
        #expect(abs(title.minX - SidebarMetrics.sessionTextInset) < 0.5, "row title \(title)")

        let full = try frames(header(home: content("home")), width: 300)
        let fullName = try #require(full[.title])
        #expect(abs(fullName.minX - SidebarMetrics.sessionTextInset) < 0.5, "full header name \(fullName)")
        #expect(full[.subtitle] != nil, "an alive home shows its subtitle")

        let minimal = try frames(header(home: content("home", hasAgent: false)), width: 300)
        let minimalName = try #require(minimal[.title])
        #expect(abs(minimalName.minX - SidebarMetrics.sessionTextInset) < 0.5, "minimal header name \(minimalName)")
        #expect(minimal[.subtitle] == nil, "an unused home shows the name only")

        let noHome = try frames(header(home: nil), width: 300)
        #expect(abs(try #require(noHome[.title]).minX - SidebarMetrics.sessionTextInset) < 0.5)
    }

    /// #589: a session's glyph sits in the gutter, centred under its project's tile and on the row's two lines; the title
    /// keeps its x at every sidebar width.
    @Test(arguments: [220.0, 260.0, 400.0])
    func aSessionsGlyphSitsInTheGutterUnderTheTile(width: Double) throws {
        for projectLeading in [SidebarMetrics.memberProjectLeading, SidebarMetrics.topLevelProjectLeading] {
            let inset = SidebarMetrics.sessionTextInset(projectLeading: projectLeading)
            let row = try frames(SidebarSessionRowView(content: content(), leadingInset: inset), width: width)
            let glyph = try #require(row[.glyph])
            let title = try #require(row[.title])
            let subtitle = try #require(row[.subtitle])
            #expect(abs(glyph.midX - SidebarMetrics.gutterCentre(textInset: inset)) < 0.5, "\(width) glyph \(glyph)")
            #expect(glyph.maxX < title.minX, "glyph \(glyph) left of title \(title)")
            #expect(abs(title.minX - inset) < 0.5, "\(width) title \(title)")
            #expect(abs(glyph.midY - (title.minY + subtitle.maxY) / 2) < 1, "glyph \(glyph) on lines \(title) \(subtitle)")
        }
    }

    /// A project header's tile owns the gutter: its home's glyph stays at the trailing edge.
    @Test func aProjectHeadersGlyphStaysAtTheTrailingEdge() throws {
        let full = try frames(header(home: content("home")), width: 300)
        let glyph = try #require(full[.glyph])
        #expect(abs(glyph.maxX - (300 - SidebarMetrics.headerHorizontalPadding)) < 0.5, "glyph \(glyph)")
    }

    /// #589: a session row trails with its slot then its tasks icon at the edge.
    @Test func aSessionRowTrailsSlotThenTasks() throws {
        var row = content(tasks: 2)
        row.slot = try SidebarRowStyleTests.runningSlot()
        row.kind = .worktree
        let parts = try frames(SidebarSessionRowView(content: row), width: 300)
        let title = try #require(parts[.title]), slot = try #require(parts[.slot]), tasks = try #require(parts[.tasks])
        #expect(title.maxX <= slot.minX && slot.maxX <= tasks.minX, "title \(title) slot \(slot) tasks \(tasks)")
        #expect(abs(tasks.maxX - (300 - SidebarMetrics.headerHorizontalPadding)) < 0.5, "tasks \(tasks)")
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

    /// A project header trails slot → tasks → glyph.
    @Test func aProjectHeaderTrailsSlotTasksThenGlyph() throws {
        var home = content("home", tasks: 1)
        home.slot = try SidebarRowStyleTests.runningSlot()
        home.kind = .root
        let parts = try frames(header(home: home), width: 300)
        let slot = try #require(parts[.slot]), tasks = try #require(parts[.tasks]), glyph = try #require(parts[.glyph])
        #expect(slot.maxX <= tasks.minX && tasks.maxX <= glyph.minX, "slot \(slot) tasks \(tasks) glyph \(glyph)")
    }

    /// The tile is centred against the two text lines of a full header.
    @Test func theTileIsCentredOnTheTwoLinesOfAFullHeader() throws {
        let full = try frames(header(home: content("home")), width: 300)
        let tile = try #require(full[.tile])
        let name = try #require(full[.title])
        let subtitle = try #require(full[.subtitle])
        #expect(tile.width == SidebarMetrics.tile && tile.height == SidebarMetrics.tile)
        let linesMid = (name.minY + subtitle.maxY) / 2
        #expect(abs(tile.midY - linesMid) < 1, "tile \(tile) lines \(name) \(subtitle)")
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
