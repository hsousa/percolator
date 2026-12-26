import AppKit
import Foundation
import Observation
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The transcript must draw its rows, pinned to the newest one, however tall they are: on a fresh open with tall
/// `/context` tables early in the conversation, when a resubscribe (after a reconnect or a daemon restart) replaces a short
/// conversation with a long window that has older items to load, and after Load earlier prepends the last page (#106).
/// Hosts `TranscriptView` on screen and reads the list's table view and pixels.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptRenderTests {
    // MARK: Fixtures

    static func paragraph(_ index: Int) -> String {
        "## Step \(index)\n\nHere is how **step \(index)** fits together, with `code` and *emphasis*.\n\n- one\n- two\n"
    }

    /// `count` text rows, a `/context`-style table report at each index in `tables`.
    static func rows(_ count: Int, tables: Set<Int>, from start: Int = 0) -> [TranscriptRow] {
        (start ..< count).map { index in
            let text = tables.contains(index) ? TranscriptScrollBenchmark.contextMessage(tables: true) : paragraph(index)
            return .text(id: "row-\(index)", text: text, isStreaming: false)
        }
    }

    /// A long conversation: paragraphs, and a table report every tenth row.
    static func longRows() -> [TranscriptRow] { rows(240, tables: Set(stride(from: 0, to: 240, by: 10))) }

    /// Shaped like the app's large conversation: prompts, tool calls and answers, the `/context` answers near the end.
    static func appShapedRows(from start: Int = 0) -> [TranscriptRow] {
        let tables: Set<Int> = [140, 148, 156, 163]
        return (start ..< 167).map { index in
            if tables.contains(index) { return .text(id: "row-\(index)", text: TranscriptScrollBenchmark.contextMessage(tables: true), isStreaming: false) }
            switch index % 4 {
            case 0: return .prompt(UserMessage(id: "row-\(index)", text: "Prompt \(index): what next?", parentToolUseID: nil))
            case 1:
                let result = ToolResult(toolUseID: "row-\(index)", content: String(repeating: "output line\n", count: 40), isError: false, truncated: false)
                return .tool(ToolRow(id: "row-\(index)", name: "Bash", input: .object(["command": .string("ls -la")]), result: result, children: []))
            default: return .text(id: "row-\(index)", text: paragraph(index), isStreaming: false)
            }
        }
    }

    static let shortRows: [TranscriptRow] = [
        .text(id: "short-0", text: "load", isStreaming: false),
        .text(id: "short-1", text: "Large transcript written.", isStreaming: false)
    ]

    // MARK: Cases

    @Test func aShortConversationReplacedByALongWindowWithOlderItemsStillDrawsItsRows() async {
        let probe = await Probe(Model(Self.shortRows, hasMore: false))
        probe.model.replace(Self.longRows(), hasMore: true)
        await probe.expectPinnedAndDrawn()
    }

    /// The agent surface's type-ahead link (#600) learns its transcript, so the composer redirects keys from this transcript only.
    @Test func theTranscriptSetsItselfInTheTypeAheadLink() async throws {
        let model = Model(Self.shortRows, hasMore: false)
        let link = ComposerTypeAheadLink()
        model.typeAheadLink = link
        let probe = await Probe(model)
        let scroll = try #require(probe.scrollView)
        #expect(link.transcript === scroll)
    }

    @Test func aLongWindowThatLosesItsOlderItemsStillDrawsItsRows() async {
        let probe = await Probe(Model(Self.longRows(), hasMore: true))
        probe.model.replace(Self.longRows(), hasMore: false)
        await probe.expectPinnedAndDrawn()
    }

    @Test(arguments: [false, true])
    func aFreshOpenWithTallTablesEarlyDrawsItsNewestRows(hasMore: Bool) async {
        await Probe(Model(Self.rows(60, tables: [0, 10, 20]), hasMore: hasMore)).expectPinnedAndDrawn()
    }

    @Test func aFreshOpenOfAnAppShapedConversationDrawsItsNewestRows() async {
        await Probe(Model(Self.appShapedRows(), hasMore: true)).expectPinnedAndDrawn()
    }

    @Test func anAppShapedWindowReplacingAShortConversationDrawsItsNewestRows() async {
        let probe = await Probe(Model(Self.shortRows, hasMore: false))
        probe.model.replace(Self.appShapedRows(from: 60), hasMore: true)
        await probe.expectPinnedAndDrawn()
    }

    /// Scrolling to the top loads the last page by itself (#1531: no press; no more after it) and the row that was first
    /// stays where it was, under Load earlier (#1610), with rows drawn. The button's own action is `TranscriptTableBehaviourTests`'.
    @Test func scrollingToTheTopLoadsTheLastEarlierPageKeepingTheReadingPosition() async throws {
        let model = Model(Self.appShapedRows(from: 60), hasMore: true)
        model.loadOlder = { [model] in
            model.replace(Self.appShapedRows(), hasMore: false)
            return true
        }
        let probe = await Probe(model)
        let coordinator = try #require(probe.coordinator)
        #expect(coordinator.core.counters.earlierLoads == 0, "opening the transcript loaded a page")
        await probe.scrollToTop()
        let table = try #require(probe.table)
        #expect(coordinator.core.counters.earlierLoads == 1)
        #expect(await waitFor { model.rows.count == 167 })
        await probe.settle()
        #expect(coordinator.items.first?.id != TranscriptItem.loadEarlierID, "Load earlier stays after the last page")
        let anchor = try #require(probe.coordinator?.tableRow(forID: "row-60"))
        let top = table.rect(ofRow: anchor).minY - table.visibleRect.minY
        let below = coordinator.core.topInset + (coordinator.core.viewport?.loadEarlierHeight ?? 0)
        #expect(top >= 0 && top <= below + Spacing.m, "the first row was at most \(below) below the top, now \(top)")
        let ink = probe.ink()
        #expect(ink > 1000, "the transcript drew \(ink) sampled pixels: blank after loading")
        #expect(probe.coordinator?.scroller.pin.isPinned == false, "loading earlier rows must not follow the bottom")
    }

    /// A tool row expanded, scrolled out of view and back, is still expanded (its flag lives in `TranscriptRowState`,
    /// not in the reused cell) and keeps its expanded height.
    @Test func anExpandedToolRowScrolledAwayAndBackStaysExpanded() async throws {
        let probe = await Probe(Model(Self.appShapedRows(), hasMore: false))
        await probe.scrollToTop()
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        let row = try #require(coordinator.tableRow(forID: "row-1"))
        let collapsed = table.rect(ofRow: row).height
        coordinator.rowState.toggle("row-1", default: false)
        await probe.settle()
        let expanded = table.rect(ofRow: row).height
        #expect(expanded > collapsed + 100, "expanding grew the row from \(collapsed) to \(expanded)")

        await probe.scrollToBottom()
        #expect(!table.visibleRect.intersects(table.rect(ofRow: row)), "the tool row is still in view")
        await probe.scrollToTop()
        #expect(coordinator.rowState.isExpanded("row-1", default: false))
        #expect(abs(table.rect(ofRow: row).height - expanded) < 1, "the row came back \(table.rect(ofRow: row).height) high, not \(expanded)")
        let cell = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: false))
        // Drawn (#736): its body shows while expanded; hosted: its output's scroll view.
        let shown = (cell as? TranscriptDrawnCell)?.isExpanded ?? (Probe.find(NSScrollView.self, in: cell) != nil)
        #expect(shown, "the tool row came back without its expanded output")
    }

    /// The last row growing as it streams, while pinned, keeps the bottom in view.
    @Test func streamingGrowthOfTheLastRowKeepsTheBottom() async {
        var rows = Self.appShapedRows(from: 100)
        let probe = await Probe(Model(rows, hasMore: false))
        var text = ""
        var heights: [CGFloat] = []
        for step in 0 ..< 6 {
            text += Self.paragraph(step) + String(repeating: "More streamed words. ", count: 30) + "\n\n"
            rows[rows.count - 1] = .text(id: "streaming", text: text, isStreaming: true)
            probe.model.replace(rows, hasMore: false)
            await probe.settle()
            await probe.expectPinnedAndDrawn()
            if let table = probe.table { heights.append(table.rect(ofRow: table.numberOfRows - 2).height) }
        }
        #expect(heights == heights.sorted() && heights.first ?? 0 < heights.last ?? 0, "the streaming row did not grow: \(heights)")
    }

    /// A reply after an empty thought (signature only), streamed in word by word to a few lines with code spans and then
    /// finished, gets the row height its content lays out at: never shorter (its first line clipped at the top, #577).
    @Test(arguments: [(false, 764.0), (true, 764.0), (true, 560.0)])
    func aStreamedReplyAfterAnEmptyThoughtGetsItsFullHeight(fast: Bool, width: CGFloat) async throws {
        let reply = "The format has synchronized `Folder` references with exception sets, plus comment support. Next I'm "
            + "reading how `xcprojformatter` prints the canonical form, so a check could keep the file stable. Next I'm "
            + "testing whether `PBXFileSystemSynchronizedRootGroup` survives a round trip through the formatter."
        var rows = Self.appShapedRows(from: 150)
        rows.append(.prompt(UserMessage(id: "prompt", text: "Go on", parentToolUseID: nil)))
        rows.append(.thinking(id: "thought", text: "", isStreaming: true))
        let model = Model(rows, hasMore: false)
        model.width = width
        let probe = await Probe(model)
        rows[rows.count - 1] = .thinking(id: "thought", text: "", isStreaming: false)
        let words = reply.split(separator: " ", omittingEmptySubsequences: false)
        for count in stride(from: 1, through: words.count, by: fast ? 1 : 3) {
            let streamed = rows + [.text(id: "reply", text: words.prefix(count).joined(separator: " "), isStreaming: true)]
            probe.model.replace(streamed, hasMore: false)
            if fast {
                await runMainLoop(for: 0.005)
            } else {
                await probe.settle()
                try expectRowsFit(probe, ids: ["thought", "reply"], when: "streamed \(count) words")
            }
        }
        // The next block (a tool call) arrives in the update that finishes the reply.
        let tool = TranscriptRow.tool(ToolRow(id: "tool", name: "Bash", input: .object(["command": .string("ls")]), result: nil, children: []))
        probe.model.replace(rows + [.text(id: "reply", text: reply, isStreaming: false), tool], hasMore: false)
        await probe.settle()
        try expectRowsFit(probe, ids: ["thought", "reply", "tool"], when: "finished")
    }

    /// A reopened conversation of empty thoughts, wrapped replies with code spans and tool calls: scrolled up from the
    /// bottom, every row in view has its full height (#577).
    @Test(arguments: [NSScroller.Style.overlay, .legacy])
    func scrollingUpAReopenedConversationOfThoughtsAndRepliesShowsFullRows(scrollers: NSScroller.Style) async throws {
        var rows: [TranscriptRow] = []
        for turn in 0 ..< 20 {
            rows.append(.thinking(id: "m\(turn)#0", text: "", isStreaming: false))
            rows.append(.text(id: "m\(turn)#1", text: "Step \(turn): the format has synchronized `Folder` references with exception "
                + "sets, plus comment support. Next I'm reading how `xcprojformatter` prints the canonical form.", isStreaming: false))
            let result = ToolResult(toolUseID: "m\(turn)#2", content: "ok", isError: false, truncated: false)
            rows.append(.tool(ToolRow(id: "m\(turn)#2", name: "Bash", input: .object(["command": .string("ls")]), result: result, children: [])))
        }
        let probe = await Probe(Model(rows, hasMore: false))
        try #require(probe.scrollView).scrollerStyle = scrollers
        await probe.settle()
        let table = try #require(probe.table)
        var offset = table.bounds.height
        while offset > 0 {
            offset -= 151
            await probe.scroll(to: offset)
            let visible = table.rows(in: table.visibleRect)
            let ids = (visible.lowerBound ..< visible.upperBound).compactMap { row in
                row > 0 && row <= rows.count ? rows[row - 1].id : nil
            }
            try expectRowsFit(probe, ids: ids, when: "at \(offset)")
        }
    }

    /// Each row's height in the table is its drawn cell's current layout's (ADR 0014).
    private func expectRowsFit(_ probe: Probe, ids: [String], when: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let coordinator = try #require(probe.coordinator, sourceLocation: sourceLocation)
        let table = try #require(probe.table, sourceLocation: sourceLocation)
        for id in ids {
            let row = try #require(coordinator.tableRow(forID: id), sourceLocation: sourceLocation)
            let view = table.view(atColumn: 0, row: row, makeIfNecessary: false)
            let drawn = try #require(view as? TranscriptDrawnCell, "\(when): \(id) is \(String(describing: view))",
                                     sourceLocation: sourceLocation)
            let layout = try #require(drawn.rowLayout, sourceLocation: sourceLocation)
            #expect(layout.version == coordinator.versions[row - 1] && layout.context == coordinator.layoutContext,
                    "\(when): \(id) draws an old layout", sourceLocation: sourceLocation)
            let natural = layout.height(drawn.expansion)
            // Under its gap (#1338).
            let height = Double(table.rect(ofRow: row).height) - coordinator.gap(ofTableRow: row)
            #expect(abs(height - natural) < 1, "\(when): \(id) is \(height) high, its content \(natural) (table \(table.bounds.width))", sourceLocation: sourceLocation)
        }
    }

    /// While reading back (not pinned), a width change keeps the first visible row where it was.
    @Test func aWidthChangeKeepsTheAnchorRow() async throws {
        let model = Model(Self.appShapedRows(), hasMore: false)
        let probe = await Probe(model)
        let table = try #require(probe.table)
        await probe.scroll(to: table.bounds.height / 2)
        #expect(probe.coordinator?.scroller.pin.isPinned == false)
        let row = table.row(at: NSPoint(x: 0, y: table.visibleRect.minY + 1))
        let before = table.rect(ofRow: row).minY - table.visibleRect.minY
        model.width = 600
        await probe.settle()
        let after = table.rect(ofRow: row).minY - table.visibleRect.minY
        #expect(abs(after - before) <= Spacing.m, "the anchor row moved from \(before) to \(after) points below the top")
        #expect(probe.ink() > 1000)
    }

    /// In the AppKit view tree, `transcript` is on the table's scroll view and no other view. What SwiftUI's own
    /// accessibility elements carry (the modifier's element, the Jump to latest pill) can't be seen here: in process
    /// SwiftUI builds no accessibility tree, since no client asks. The UI tests cover that.
    @Test func amongTheViewsOnlyTheScrollViewCarriesTheTranscriptIdentifier() async throws {
        let probe = await Probe(Model(Self.appShapedRows(), hasMore: false))
        await probe.scrollToTop()
        // Views, plus any accessibility children that do exist.
        var matches: [String] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ element: Any) {
            guard let object = element as? NSObject, seen.insert(ObjectIdentifier(object)).inserted, seen.count < 20_000,
                  let element = element as? NSAccessibilityProtocol else { return }
            if element.accessibilityIdentifier() == "transcript" { matches.append(String(describing: type(of: element))) }
            if let view = element as? NSView { view.subviews.forEach(visit) }
            (element.accessibilityChildren() ?? []).forEach(visit)
        }
        visit(probe.host)
        #expect(matches == ["NSScrollView"], "transcript names \(matches)")
    }

    // MARK: Harness

    @Observable @MainActor final class Model {
        var rows: [TranscriptRow]
        var hasMore: Bool
        var width: CGFloat = 764
        /// A pane divider being dragged (`\.panesResizing`).
        var panesResizing = false
        /// The transcript's height (the room a growing strip below it leaves).
        var height: CGFloat = 502
        /// The window's content the transcript sits in, top-aligned.
        var frameWidth: CGFloat = 764
        var frameHeight: CGFloat = 502
        var loadOlder: (@MainActor @Sendable () async -> Bool) = { false }
        var isLoadingOlder = false
        /// The agent's surface state, as its host hands it (ADR 0016).
        var surface = AgentSurfaceState()
        var isTurnActive = false
        var offersRetry = true
        /// Retry presses (the surface's retry closure).
        @ObservationIgnored var retries = 0
        var reader: MessageReader?
        var queue: QueueActions?
        var fork: ForkAction?
        var providerInfo: ProviderInfo?
        var linkPreviewer: LinkPreviewer?
        var showsTranscript = true
        /// Text arriving animates (#233): off unless a test turns it on (as under `-UITesting`).
        var textMotion = false
        /// The rows are a warm agent's catch-up (#637).
        var catchesUp = false
        /// Finished turns fold (#1508), as on the agent surface.
        var foldsTurns = false
        var typeAheadLink: ComposerTypeAheadLink?
        /// The agent's layout store (ADR 0014); nil: the table keeps its own.
        var layouts: TranscriptLayoutSource?
        /// File links and inline images (#477); nil: none.
        var files: TranscriptFiles?
        /// Where Copy writes (tests record; never the clipboard).
        var pasteboard = MessagePasteboard { _ in }
        /// The surface's Open in Tasks (nil: none) and its task keys by tool call.
        var openTask: ((String) -> Void)?
        var taskKeys: [String: String] = [:]
        /// What a pending question row's hosted card needs (#939); nil: it shows none.
        @ObservationIgnored var pendingQuestionHost: PendingQuestionHost?

        init(_ rows: [TranscriptRow], hasMore: Bool) {
            self.rows = rows
            self.hasMore = hasMore
        }

        func replace(_ rows: [TranscriptRow], hasMore: Bool) {
            self.rows = rows
            self.hasMore = hasMore
        }
    }

    struct Harness: View {
        let model: Model

        var body: some View {
            Group {
                if model.showsTranscript {
                    TranscriptView(
                        rows: model.rows, isTurnActive: model.isTurnActive, retry: model.offersRetry ? { [model] in model.retries += 1 } : nil, hasMore: model.hasMore,
                        isLoadingOlder: model.isLoadingOlder, loadOlder: model.loadOlder, state: model.surface
                    )
                }
            }
                .environment(\.messageActionContext, MessageActionContext(
                    pasteboard: model.pasteboard, reader: model.reader, queue: model.queue, fork: model.fork))
                .environment(\.providerInfo, model.providerInfo)
                .environment(\.linkPreviewer, model.linkPreviewer)
                .environment(\.composerTypeAheadLink, model.typeAheadLink)
                .environment(\.transcriptLayouts, model.layouts)
                .environment(\.pendingQuestionHost, model.pendingQuestionHost)
                .environment(\.textMotion, model.textMotion)
                .environment(\.panesResizing, model.panesResizing)
                .environment(\.transcriptCatchesUp, model.catchesUp)
                .environment(\.transcriptFoldsTurns, model.foldsTurns)
                .environment(\.transcriptFiles, model.files)
                .environment(\.openTask, model.openTask)
                .environment(\.taskKeysByToolUse, model.taskKeys)
                .frame(width: model.width, height: model.height)
                .frame(width: model.frameWidth, height: model.frameHeight, alignment: .top)
        }
    }

    /// A window hosting the transcript; settles after every change it makes.
    @MainActor final class Probe {
        let model: Model
        let host: NSHostingView<Harness>
        let window: NSWindow

        /// `scrollers`: the transcript's scroller style from before the window opens (hosted tests pin overlay, #1143).
        init(_ model: Model, scrollers: NSScroller.Style = .overlay) async {
            self.model = model
            host = NSHostingView(rootView: Harness(model: model))
            let window = TestWindow(width: 764, height: 502)
            window.contentView = host
            if scrollers != .overlay {
                host.layoutSubtreeIfNeeded()
                Self.find(NSScrollView.self, in: host)?.scrollerStyle = scrollers
            }
            // Ordered in (off-screen) so it lays out and draws like a visible window.
            window.show()
            self.window = window
            await settle()
        }

        isolated deinit { window.close() }

        var table: NSTableView? { Self.find(NSTableView.self, in: host) }
        var scrollView: NSScrollView? { Self.find(NSScrollView.self, in: host) }
        var coordinator: TranscriptTableCoordinator? { (table as? TranscriptTableView)?.coordinator }

        /// Runs the run loop until `condition` holds and the list's scroll position and size have held still for several
        /// passes (an update can take a few: SwiftUI's transaction, the table's reload, the bottom anchor's scroll), or a
        /// generous cap on passes with `condition` holding: one that doesn't hold yet (layouts still landing in a loaded
        /// run, #1176) is waited for, the suite's time limit catching one that never does. Suspends between passes
        /// (`runMainLoop`): other main-actor tests and this one's tasks run meanwhile (#452).
        func settle(until condition: () -> Bool = { true }) async {
            var last: [CGFloat] = []
            var stable = 0
            var passes = 0
            while passes < 100 {
                host.layoutSubtreeIfNeeded()
                await runMainLoop(for: 0.03)
                if Task.isCancelled { return }
                let visible = scrollView?.documentVisibleRect ?? .zero
                let now = [visible.minY, visible.height, scrollView?.documentView?.frame.height ?? 0, CGFloat(table?.numberOfRows ?? 0)]
                let holds = condition()
                if holds { passes += 1 }
                stable = now == last && holds ? stable + 1 : 0
                last = now
                if stable >= 8 { return }
            }
        }

        func scrollToTop() async { await scroll(to: 0) }

        func scrollToBottom() async { await scroll(to: (scrollView?.documentView?.frame.height ?? 0) - (scrollView?.contentView.bounds.height ?? 0)) }

        func scroll(to offset: CGFloat) async {
            guard let scrollView else { return }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, offset)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            await settle()
        }

        /// The bitmap scale `ink()` draws at, whatever the screen's (#1143: a 1x display, as on CI runners, samples a
        /// quarter of the pixels a Retina one does).
        static let inkScale: CGFloat = 2

        /// The sampled pixels that differ from the background: a blank viewport has none.
        func ink() -> Int {
            let bounds = host.bounds
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * Self.inkScale), pixelsHigh: Int(bounds.height * Self.inkScale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return 0 }
            rep.size = bounds.size
            host.cacheDisplay(in: bounds, to: rep)
            let background = rep.colorAt(x: 2, y: 2)
            var ink = 0
            for row in stride(from: 0, to: rep.pixelsHigh, by: 4) {
                for column in stride(from: 0, to: rep.pixelsWide, by: 4) where rep.colorAt(x: column, y: row) != background { ink += 1 }
            }
            return ink
        }

        /// Settled at the bottom, with the newest row in view and drawn.
        func expectPinnedAndDrawn(sourceLocation: SourceLocation = #_sourceLocation) async {
            await settle()
            let ink = ink()
            #expect(ink > 1000, "the transcript drew \(ink) sampled pixels: blank", sourceLocation: sourceLocation)
            guard let table = table else {
                Issue.record("no table view in the transcript", sourceLocation: sourceLocation)
                return
            }
            let visible = table.visibleRect
            let newest = table.numberOfRows - 2  // the last row is the bottom sentinel
            #expect(newest >= 0 && table.rect(ofRow: newest).intersects(visible), "the newest row is not in view", sourceLocation: sourceLocation)
            #expect(visible.maxY >= table.bounds.maxY - TranscriptPin.tolerance, "not at the bottom: \(visible) of \(table.bounds)", sourceLocation: sourceLocation)
        }

        static func find<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
            view as? View ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
    }
}
