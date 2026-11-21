#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The footer's grid, measured: every account row puts its mark, bar and percent at the same x with the same width.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct FooterLayoutTests {
    private let long = "an-account-label-that-is-far-too-long-to-fit-in-a-narrow-sidebar-footer-row"

    private func rows(_ count: Int, longLabel: Bool = false, noUsage: Bool = false) -> [FooterAccountRow] {
        let accounts = (1..<count).map {
            FooterModelTests.account("a\($0)", label: longLabel && $0 == 1 ? long : "Acct \($0)", created: Double($0))
        }
        var usage: [AccountID: AccountUsage] = [:]
        if !noUsage {
            usage["default"] = FooterModelTests.usage(five: 0.62)
            for account in accounts { usage[account.id] = FooterModelTests.usage(five: 0.1 * Double(account.createdAt.timeIntervalSince1970)) }
        }
        return FooterModelTests.rows(count == 1 ? [] : accounts, usage: usage)
    }

    private func slotFrames(_ rows: [FooterAccountRow], width: Double = 260) throws -> [FooterLayoutSlot: CGRect] {
        try frames(ProvidersCard(rows: rows), width: width)
    }

    private func column(_ part: FooterLayoutPart, in rows: [FooterAccountRow], _ f: [FooterLayoutSlot: CGRect]) throws -> [CGRect] {
        try rows.map { try #require(f[FooterLayoutSlot(row: $0.id, part: part)], "\($0.id) \(part)") }
    }

    @Test(arguments: [1, 3, 4])
    func markBarAndPercentShareXAndWidthAcrossRows(count: Int) throws {
        let rows = rows(count)
        #expect(rows.count == count)
        let f = try slotFrames(rows)
        for (part, width) in [(FooterLayoutPart.mark, SidebarFooterMetrics.markWidth), (.bar, SidebarFooterMetrics.barWidth),
                              (.percent, SidebarFooterMetrics.percentWidth)] {
            let column = try column(part, in: rows, f)
            #expect(column.allSatisfy { abs($0.minX - column[0].minX) < 0.5 }, "\(part) x \(column)")
            #expect(column.allSatisfy { abs($0.width - width) < 0.5 }, "\(part) width \(column)")
        }
        let bars = try column(.bar, in: rows, f)
        #expect(bars.allSatisfy { abs($0.height - SidebarFooterMetrics.barHeight) < 0.5 }, "bar height \(bars)")
        let percents = try column(.percent, in: rows, f)
        #expect(abs(percents[0].maxX - bars[0].maxX - SidebarFooterMetrics.columnSpacing - SidebarFooterMetrics.percentWidth) < 0.5)
    }

    @Test func aVeryLongAccountLabelTruncatesWithoutMovingTheBar() throws {
        let plain = rows(3)
        let longer = rows(3, longLabel: true)
        let base = try slotFrames(plain)
        let f = try slotFrames(longer)
        let longLabel = try #require(f[FooterLayoutSlot(row: longer[1].id, part: .label)])
        let shortLabel = try #require(f[FooterLayoutSlot(row: longer[2].id, part: .label)])
        // Without lineLimit(1) the long label wraps and its row grows taller than a short one.
        #expect(abs(longLabel.height - shortLabel.height) < 0.5, "label wrapped: \(longLabel.height) vs \(shortLabel.height)")
        for (a, b) in zip(try column(.bar, in: plain, base), try column(.bar, in: longer, f)) {
            #expect(abs(a.minX - b.minX) < 0.5 && abs(a.width - b.width) < 0.5, "\(a) vs \(b)")
        }
        for r in try column(.percent, in: longer, f) { #expect(r.maxX <= 260 + 0.5) }
    }

    @Test func aRowWithoutUsageKeepsTheBarFrame() throws {
        let none = rows(3, noUsage: true)
        let some = rows(3)
        let a = try column(.bar, in: none, try slotFrames(none))
        let b = try column(.bar, in: some, try slotFrames(some))
        for (x, y) in zip(a, b) { #expect(abs(x.minX - y.minX) < 0.5 && abs(x.width - y.width) < 0.5 && abs(x.height - y.height) < 0.5) }
        #expect(AccountUsageRowText.percent(none[0]) == StatusBarModel.dash)
        #expect(AccountUsageRowText.isStale(none[0]))
    }

    @Test func buildQueueCardWithoutPoolsDrawsNothing() {
        let empty = SlotSnapshot(revision: 1, pools: [], jobs: [])
        #expect(!BuildQueueCard.isVisible(empty))
        let view = BuildQueueCard(snapshot: empty, entries: [], sessionName: { _ in nil }, projectTile: Self.tile, onRunNext: { _ in }, onCancel: { _ in })
        let size = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 260, height: 400))
        #expect(size.height == 0, "empty card is \(size)")
        let full = BuildQueueCard(snapshot: SlotSnapshot(revision: 1, pools: [SlotPool(name: "xcode", budget: 4, used: 1)], jobs: []),
                                  entries: [], sessionName: { _ in nil }, projectTile: Self.tile, onRunNext: { _ in }, onCancel: { _ in })
        #expect(NSHostingController(rootView: full).sizeThatFits(in: CGSize(width: 260, height: 400)).height > 0)
    }

    static func tile(_ job: SlotJob) -> SlotProjectTile { SlotProjectTile(project: nil, name: job.project, icon: .default, tint: nil) }

    /// Queue rows draw for running, waiting and finished jobs, with and without Cancel (the menu bar has none), and name
    /// only the jobs that have a session.
    @Test func queueRowsAskForSessionNamesAndDrawWithOrWithoutCancel() {
        let pools = [SlotPool(name: "xcode", budget: 4, used: 2)]
        let mine = SlotPresentationTests.mine
        let entries = [
            SlotQueueEntry(job: SlotPresentationTests.job("xcode:0", state: .running, session: nil), finish: .exit(1), finishedAt: SlotPresentationTests.now),
            SlotQueueEntry(job: SlotPresentationTests.job("xcode:1", state: .running, weight: 2, admittedAgo: 60)),
            SlotQueueEntry(job: SlotPresentationTests.job("xcode:2", state: .waiting, position: 1)),
            SlotQueueEntry(job: SlotPresentationTests.job("xcode:3", state: .waiting, position: 2, session: nil)),
        ]
        func height(_ entries: [SlotQueueEntry], cancel: Bool) -> (CGFloat, [SessionID]) {
            var asked: [SessionID] = []
            let list = SlotQueueList(
                pools: pools, entries: entries, sessionName: { asked.append($0); return "snt-1" }, projectTile: Self.tile,
                onRunNext: { _ in }, onCancel: cancel ? { _ in } : nil)
            let size = NSHostingController(rootView: list).sizeThatFits(in: CGSize(width: 260, height: 800))
            return (size.height, asked)
        }
        let (empty, none) = height([], cancel: true)
        #expect(none.isEmpty)
        for cancel in [true, false] {
            let (full, asked) = height(entries, cancel: cancel)
            #expect(full > empty + 80, "four rows add \(full - empty) pt (cancel \(cancel))")
            #expect(Set(asked) == [mine])
        }
    }

    /// A list whose rows open a detail popover (the footer card) draws the same rows as one that opens windows.
    @Test func aListWithADetailPopoverDrawsTheSameRows() {
        let pools = [SlotPool(name: "xcode", budget: 4, used: 1)]
        let entries = SlotQueueEntry.live([
            SlotPresentationTests.job("xcode:1", state: .running, admittedAgo: 60), SlotPresentationTests.job("xcode:2", state: .waiting, position: 1),
        ])
        let plain = SlotQueueList(pools: pools, entries: entries, sessionName: { _ in "s" }, projectTile: Self.tile, onRunNext: { _ in }, onCancel: { _ in })
        let detailed = SlotQueueList(
            pools: pools, entries: entries, sessionName: { _ in "s" }, projectTile: Self.tile, onRunNext: { _ in }, onCancel: { _ in },
            detail: { (job: SlotJob) in Text(verbatim: job.id) })
        let size = CGSize(width: 260, height: 800)
        let a = NSHostingController(rootView: plain).sizeThatFits(in: size).height
        let b = NSHostingController(rootView: detailed).sizeThatFits(in: size).height
        #expect(a > 40 && abs(a - b) < 0.5, "plain \(a) vs detailed \(b)")
    }

    /// The footer card lists every job and scrolls past `listMaxHeight`: its height stops growing there however long
    /// the queue gets. Without a cap (the menu bar, which scrolls its own) every job adds a row.
    @Test func aCappedListStopsGrowingAtItsCap() async {
        let pools = [SlotPool(name: "xcode", budget: 4, used: 1)]
        func height(waiting: Int, capped: Bool) async -> CGFloat {
            let jobs = [SlotPresentationTests.job("xcode:r", state: .running, admittedAgo: 60)]
                + (0..<waiting).map { SlotPresentationTests.job("xcode:w\($0)", state: .waiting, position: $0 + 1) }
            let list = SlotQueueList(
                pools: pools, entries: SlotQueueEntry.live(jobs), sessionName: { _ in "snt-1" }, projectTile: Self.tile,
                onRunNext: { _ in }, onCancel: { _ in }, maxListHeight: capped ? SlotQueueListMetrics.listMaxHeight : nil)
            let controller = NSHostingController(rootView: list)
            controller.view.frame = CGRect(x: 0, y: 0, width: 260, height: 2000)
            controller.view.layoutSubtreeIfNeeded()
            // The scroll area takes its height from the measured rows: one more layout pass after the measurement.
            await runMainLoop(for: 0.05)
            controller.view.layoutSubtreeIfNeeded()
            return controller.sizeThatFits(in: CGSize(width: 260, height: 2000)).height
        }
        let short = await height(waiting: 1, capped: true)
        let long = await height(waiting: 30, capped: true)
        #expect(short > 0 && long > short, "short \(short) long \(long)")
        #expect(long <= SlotQueueListMetrics.listMaxHeight + 120, "the capped list grew to \(long)")
        #expect(await height(waiting: 30, capped: false) > SlotQueueListMetrics.listMaxHeight + 400, "the uncapped list stopped listing every job")
    }

    @Test func poolMetersShareBarXAndWidthAcrossPoolsAndOnlyGatingPoolsHaveOne() throws {
        let pools = [SlotPool(name: "vm", budget: 2, used: 1), SlotPool(name: "tests", budget: 64, used: 3), SlotPool(name: "xcode", budget: 12, used: 10)]
        let f = try frames(SlotQueueList(pools: pools, entries: [], sessionName: { _ in nil }, projectTile: Self.tile, onRunNext: nil, onCancel: nil),
                           width: 300)
        func slot(_ pool: String, _ part: FooterLayoutPart) throws -> CGRect {
            try #require(f[FooterLayoutSlot(row: "slots-pool-\(pool)", part: part)], "\(pool) \(part)")
        }
        #expect(f[FooterLayoutSlot(row: "slots-pool-tests", part: .bar)] == nil, "the tests pool has a meter")
        let metered = ["vm", "xcode"]
        let bars = try metered.map { try slot($0, .bar) }
        #expect(bars[0].width > 40)
        #expect(abs(bars[0].minX - bars[1].minX) < 0.5 && abs(bars[0].width - bars[1].width) < 0.5, "bars \(bars)")
        #expect(bars.allSatisfy { abs($0.height - SidebarFooterMetrics.barHeight) < 0.5 }, "bar height \(bars)")
        let texts = try metered.map { try slot($0, .percent) }
        #expect(abs(texts[0].maxX - texts[1].maxX) < 0.5, "trailing text \(texts)")
        let names = try metered.map { try slot($0, .label) }
        #expect(abs(names[0].minX - names[1].minX) < 0.5)
    }

    @Test func buildQueueSummaryText() {
        let pool = SlotPool(name: "xcode", budget: 4, used: 0)
        #expect(BuildQueueCard.summaryText(for: SlotSnapshot(revision: 1, pools: [pool], jobs: [])) == "Idle")
        let jobs = [SlotPresentationTests.job("a", state: .running), SlotPresentationTests.job("b", state: .running), SlotPresentationTests.job("c", state: .waiting, position: 1)]
        #expect(BuildQueueCard.summaryText(for: SlotSnapshot(revision: 1, pools: [pool], jobs: jobs)) == "2 running · 1 waiting")
        // Nothing queued, but a failure still lingers: the collapsed card says so (#746); a success doesn't.
        let idle = SlotSnapshot(revision: 1, pools: [pool], jobs: [])
        let failed = SlotQueueEntry(job: SlotPresentationTests.job("x", state: .running), finish: .exit(65), finishedAt: SlotPresentationTests.now)
        let succeeded = SlotQueueEntry(job: SlotPresentationTests.job("y", state: .running), finish: .exit(0), finishedAt: SlotPresentationTests.now)
        #expect(BuildQueueCard.summaryText(for: idle, entries: [failed]) == "1 failed")
        #expect(BuildQueueCard.summaryText(for: idle, entries: [failed, failed, succeeded]) == "2 failed")
        #expect(BuildQueueCard.summaryText(for: idle, entries: [succeeded]) == "Idle")
        #expect(BuildQueueCard.summaryText(for: SlotSnapshot(revision: 1, pools: [pool], jobs: jobs), entries: [failed]) == "2 running · 1 waiting")
    }

    // MARK: Harness

    private func frames<V: View>(_ view: V, width: Double) throws -> [FooterLayoutSlot: CGRect] {
        let box = FooterFramesBox()
        let root = view
            .frame(width: width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .overlayPreferenceValue(FooterLayoutAnchors.self) { anchors in
                GeometryReader { proxy in
                    Color.clear.preference(key: FooterFramesKey.self, value: anchors.mapValues { proxy[$0] })
                }
            }
            .onPreferenceChange(FooterFramesKey.self) { box.frames = $0 }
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

@MainActor private final class FooterFramesBox { var frames: [FooterLayoutSlot: CGRect]? }

private struct FooterFramesKey: PreferenceKey {
    static let defaultValue: [FooterLayoutSlot: CGRect]? = nil
    static func reduce(value: inout [FooterLayoutSlot: CGRect]?, nextValue: () -> [FooterLayoutSlot: CGRect]?) {
        value = value ?? nextValue()
    }
}

@Suite(.timeLimit(.minutes(1))) struct AccountUsageRowTextTests {
    @Test func labelAndValueCarryTheFiveHourWindow() throws {
        let rows = FooterModelTests.rows(
            [FooterModelTests.account("a", label: "Work", created: 1)], usage: ["a": FooterModelTests.usage(five: 0.62)])
        let work = try #require(rows.first { $0.id == "a" })
        let window = try #require(work.fiveHour)
        #expect(AccountUsageRowText.label(work) == "Claude, Work, \(window.accessibilityLabel)")
        #expect(AccountUsageRowText.value(work) == window.spoken)
        #expect(AccountUsageRowText.percent(work) == "62%")
        #expect(!AccountUsageRowText.isStale(work))
    }

    @Test func noWindowSaysNoUsageYetAndAUnlabelledAccountOmitsTheName() {
        let row = FooterModelTests.rows()[0]
        #expect(AccountUsageRowText.label(row) == "Claude, no usage data yet")
        #expect(AccountUsageRowText.value(row) == "")
    }

    @Test func pastTheResetIsStaleWithADash() {
        let row = FooterModelTests.rows(usage: ["default": FooterModelTests.usage(five: 0.5, resetsIn: -60)])[0]
        #expect(AccountUsageRowText.isStale(row))
        #expect(AccountUsageRowText.percent(row) == StatusBarModel.dash)
    }
}
#endif
