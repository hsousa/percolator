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
            usage["default"] = FooterModelTests.usage(five: 0.62, seven: 0.18)
            for account in accounts {
                let n = account.createdAt.timeIntervalSince1970
                usage[account.id] = FooterModelTests.usage(five: 0.1 * n, seven: n == 2 ? nil : 0.05 * n)
            }
        }
        return FooterModelTests.rows(count == 1 ? [] : accounts, usage: usage)
    }

    private func slotFrames(_ rows: [FooterAccountRow], width: Double = 260) throws -> [FooterLayoutSlot: CGRect] {
        try frames(ProvidersCard(rows: rows), width: width)
    }

    private func column(_ part: FooterLayoutPart, in rows: [FooterAccountRow], _ f: [FooterLayoutSlot: CGRect]) throws -> [CGRect] {
        try rows.map { try #require(f[FooterLayoutSlot(row: $0.id, part: part)], "\($0.id) \(part)") }
    }

    /// Both meters (5-hour, then weekly) share x and width across rows, a row missing its weekly window (account 2)
    /// included; bars only, no percents (#364).
    @Test(arguments: [1, 3, 4])
    func markAndBothBarsShareXAndWidthAcrossRows(count: Int) throws {
        let rows = rows(count)
        #expect(rows.count == count)
        let f = try slotFrames(rows)
        for (part, width) in [(FooterLayoutPart.mark, SidebarFooterMetrics.markWidth), (.bar, SidebarFooterMetrics.barWidth),
                              (.weekBar, SidebarFooterMetrics.barWidth)] {
            let column = try column(part, in: rows, f)
            #expect(column.allSatisfy { abs($0.minX - column[0].minX) < 0.5 }, "\(part) x \(column)")
            #expect(column.allSatisfy { abs($0.width - width) < 0.5 }, "\(part) width \(column)")
            #expect(column.allSatisfy { abs($0.height - SidebarFooterMetrics.barHeight) < 0.5 } || part == .mark, "\(part) height")
        }
        for row in rows { #expect(f[FooterLayoutSlot(row: row.id, part: .percent)] == nil, "\(row.id) draws a percent") }
        // 5-hour bar, then the weekly bar, which ends the row.
        let fiveBar = try column(.bar, in: rows, f)[0]
        let weekBar = try column(.weekBar, in: rows, f)[0]
        #expect(abs(weekBar.minX - fiveBar.maxX - SidebarFooterMetrics.columnSpacing) < 0.5, "week bar \(weekBar) after 5h bar \(fiveBar)")
        #expect(try column(.weekBar, in: rows, f).allSatisfy { abs($0.maxX - (260 - Spacing.m)) < 0.5 })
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
        for part in [FooterLayoutPart.bar, .weekBar] {
            for (a, b) in zip(try column(part, in: plain, base), try column(part, in: longer, f)) {
                #expect(abs(a.minX - b.minX) < 0.5 && abs(a.width - b.width) < 0.5, "\(part) \(a) vs \(b)")
            }
        }
        for r in try column(.weekBar, in: longer, f) { #expect(r.maxX <= 260 + 0.5) }
    }

    @Test func aRowWithoutUsageKeepsBothBarFrames() throws {
        let none = rows(3, noUsage: true)
        let some = rows(3)
        let fn = try slotFrames(none)
        let fs = try slotFrames(some)
        for part in [FooterLayoutPart.bar, .weekBar] {
            for (x, y) in zip(try column(part, in: none, fn), try column(part, in: some, fs)) {
                #expect(abs(x.minX - y.minX) < 0.5 && abs(x.width - y.width) < 0.5 && abs(x.height - y.height) < 0.5, "\(part)")
            }
        }
        #expect(AccountUsageRowText.isStale(none[0].fiveHour) && AccountUsageRowText.isStale(none[0].sevenDay))
    }

    @Test func buildQueueCardWithoutPoolsDrawsNothing() {
        let empty = SlotSnapshot(revision: 1, pools: [], jobs: [])
        #expect(!BuildQueueSummary.isVisible(empty))
        #expect(Self.cardHeight(empty) == 0)
        let idle = SlotSnapshot(revision: 1, pools: [SlotPool(name: "xcode", budget: 4, used: 1)], jobs: [])
        #expect(Self.cardHeight(idle) > 0)
    }

    private static func cardHeight(_ snapshot: SlotSnapshot) -> CGFloat {
        let card = BuildQueueCard(
            snapshot: snapshot, entries: SlotQueueEntry.live(snapshot.jobs), sessionName: { _ in "a session with quite a long name" },
            projectTile: tile, presentation: .constant(BuildQueuePresentation()), popover: { EmptyView() })
        return NSHostingController(rootView: card).sizeThatFits(in: CGSize(width: 220, height: 2000)).height
    }

    /// One to four lines (#1378): two running jobs and "+n running" are the most it draws, whatever is queued or booted.
    @Test func theQueueCardsHeightIsBounded() {
        func height(running: Int, waiting: Int = 0) -> CGFloat {
            let jobs = (0..<running).map { SlotPresentationTests.job("r\($0)", state: .running, admittedAgo: 60) }
                + (0..<waiting).map { SlotPresentationTests.job("w\($0)", state: .waiting, position: $0 + 1) }
            return Self.cardHeight(SlotSnapshot(revision: 1, pools: [SlotPool(name: "xcode", budget: 4, used: 1)], jobs: jobs))
        }
        let heights = (0...3).map { height(running: $0) }
        #expect(zip(heights, heights.dropFirst()).allSatisfy { $0 < $1 }, "heights \(heights)")
        #expect(height(running: 30, waiting: 30) == heights[3])
        #expect(height(running: 0, waiting: 30) == heights[0])
        #expect(heights[3] < 100, "four lines take \(heights[3])")
    }

    /// A selected row's detail widens the popover beside the list, which keeps its width.
    @Test func aSelectionWidensThePopover() {
        func size(_ selection: BuildQueuePresentation.Selection?) -> CGSize {
            let view = BuildQueuePopover(selection: selection) { Text(verbatim: "list") } detail: { _ in Color.clear.frame(width: 300, height: 400) }
            return NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 2000, height: 2000))
        }
        let list = size(nil), both = size(.job("a"))
        #expect(list.width == ContentWidth.buildQueueList && list.height < 100)
        #expect(both.width >= list.width + 300 && both.width < list.width + 310 && both.height == 400, "with detail \(both)")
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

    /// Marking the selected row (the footer's popover) moves nothing.
    @Test func aSelectedRowKeepsTheListsHeight() {
        let entries = SlotQueueEntry.live([
            SlotPresentationTests.job("xcode:1", state: .running, admittedAgo: 60), SlotPresentationTests.job("xcode:2", state: .waiting, position: 1),
        ])
        let plain = SlotQueueList(
            pools: [SlotPool(name: "xcode", budget: 4, used: 1)], entries: entries, sessionName: { _ in "s" }, projectTile: Self.tile,
            onRunNext: { _ in }, onCancel: { _ in }, onOpen: { _ in })
        let size = CGSize(width: 260, height: 800)
        let a = NSHostingController(rootView: plain).sizeThatFits(in: size).height
        let b = NSHostingController(rootView: plain.selection(.job("xcode:1"))).sizeThatFits(in: size).height
        #expect(a > 40 && abs(a - b) < 0.5, "plain \(a) vs selected \(b)")
    }

    /// The footer's popover lists every job and scrolls past `listMaxHeight`: its height stops growing there however long
    /// the queue gets. Without a cap (the menu bar, which scrolls its own) every job adds a row.
    @Test func aCappedListStopsGrowingAtItsCap() async {
        let pools = [SlotPool(name: "xcode", budget: 4, used: 1)]
        func height(waiting: Int, capped: Bool) async -> CGFloat {
            let jobs = [SlotPresentationTests.job("xcode:r", state: .running, admittedAgo: 60)]
                + (0..<waiting).map { SlotPresentationTests.job("xcode:w\($0)", state: .waiting, position: $0 + 1) }
            let list = SlotQueueList(
                pools: pools, entries: SlotQueueEntry.live(jobs), sessionName: { _ in "snt-1" }, projectTile: Self.tile,
                onRunNext: { _ in }, onCancel: { _ in }, maxListHeight: capped ? BuildQueueSummary.listMaxHeight : nil)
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

    private static func booted(_ count: Int) -> SlotSnapshot {
        let reasons = BootedSimulatorReason.allCases
        let devices = (0..<count).map { index in
            BootedSimulator(
                udid: "U\(index)", name: "iPad Pro 13-inch", checkout: "ptr-03", outside: reasons[index % reasons.count] == .outside,
                reason: reasons[index % reasons.count], footprintBytes: 10_200_000_000)
        }
        return SlotSnapshot(
            revision: 1, pools: [SlotPool(name: "xcode", budget: 4, used: 1)], jobs: [], simulators: devices, simulatorCap: 4)
    }

    /// Simulator rows (ADR 0044) share the cap with the jobs, however many of either there are.
    @Test func jobsAndSimulatorsShareTheCap() async {
        func height(jobs: Int, simulators: Int, capped: Bool = true) async -> CGFloat {
            let snapshot = Self.booted(simulators)
            let section = SlotSimulatorSection(
                snapshot: snapshot,
                owner: { device in
                    device.reason == .live
                        ? SlotSimulatorOwner(project: "game", session: "Editor", tile: Self.tile(SlotPresentationTests.job("t", state: .running)))
                        : nil
                },
                onShowSession: { _ in }, onShutDown: { _ in }, onKeep: { _ in })
            let list = SlotQueueList(
                pools: snapshot.pools,
                entries: SlotQueueEntry.live((0..<jobs).map { SlotPresentationTests.job("xcode:\($0)", state: .waiting, position: $0 + 1) }),
                sessionName: { _ in "snt-1" }, projectTile: Self.tile, onRunNext: nil, onCancel: nil,
                maxListHeight: capped ? SlotQueueListMetrics.listMaxHeight : nil
            ).simulators(section)
            let controller = NSHostingController(rootView: list)
            controller.view.frame = CGRect(x: 0, y: 0, width: 260, height: 2000)
            let window = NSWindow(contentRect: controller.view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            controller.view.layoutSubtreeIfNeeded()
            await runMainLoop(for: 0.5)
            controller.view.layoutSubtreeIfNeeded()
            return controller.sizeThatFits(in: CGSize(width: 260, height: 2000)).height
        }
        // Meters and two headers on top of the rows.
        let chrome: CGFloat = 130
        let few = await height(jobs: 1, simulators: 2)
        let many = await height(jobs: 12, simulators: 12)
        #expect(few > 80 && many > few, "few \(few) many \(many)")
        #expect(many <= SlotQueueListMetrics.listMaxHeight + chrome, "the capped sections grew to \(many)")
        #expect(await height(jobs: 0, simulators: 12) <= SlotQueueListMetrics.listMaxHeight + chrome)
        #expect(await height(jobs: 12, simulators: 12, capped: false) > SlotQueueListMetrics.listMaxHeight + 400)
    }

    @Test func theSimulatorMeterSharesThePoolMetersColumns() throws {
        let snapshot = Self.booted(6)
        let section = SlotSimulatorSection(snapshot: snapshot, owner: { _ in nil })
        let list = SlotQueueList(pools: snapshot.pools, entries: [], sessionName: { _ in nil }, projectTile: Self.tile, onRunNext: nil, onCancel: nil)
            .simulators(section)
        let f = try frames(list, width: 300)
        let pool = try #require(f[FooterLayoutSlot(row: "slots-pool-xcode", part: .bar)])
        let simulators = try #require(f[FooterLayoutSlot(row: "build-queue-sim-meter", part: .bar)])
        #expect(abs(pool.minX - simulators.minX) < 0.5 && abs(pool.width - simulators.width) < 0.5)
        #expect(simulators.width > 40 && simulators.minY > pool.minY)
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
        #expect(BuildQueueSummary.text(for: SlotSnapshot(revision: 1, pools: [pool], jobs: [])) == "Idle")
        let jobs = [SlotPresentationTests.job("a", state: .running), SlotPresentationTests.job("b", state: .running), SlotPresentationTests.job("c", state: .waiting, position: 1)]
        #expect(BuildQueueSummary.text(for: SlotSnapshot(revision: 1, pools: [pool], jobs: jobs)) == "2 running · 1 waiting")
        // Nothing queued, but a failure still lingers: the collapsed card says so (#746); a success doesn't.
        let idle = SlotSnapshot(revision: 1, pools: [pool], jobs: [])
        let failed = SlotQueueEntry(job: SlotPresentationTests.job("x", state: .running), finish: .exit(65), finishedAt: SlotPresentationTests.now)
        let succeeded = SlotQueueEntry(job: SlotPresentationTests.job("y", state: .running), finish: .exit(0), finishedAt: SlotPresentationTests.now)
        #expect(BuildQueueSummary.text(for: idle, entries: [failed]) == "1 failed")
        #expect(BuildQueueSummary.text(for: idle, entries: [failed, failed, succeeded]) == "2 failed")
        #expect(BuildQueueSummary.text(for: idle, entries: [succeeded]) == "Idle")
        #expect(BuildQueueSummary.text(for: SlotSnapshot(revision: 1, pools: [pool], jobs: jobs), entries: [failed]) == "2 running · 1 waiting")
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
    private static func work(_ usage: AccountUsage) throws -> FooterAccountRow {
        try #require(FooterModelTests.rows([FooterModelTests.account("a", label: "Work", created: 1)], usage: ["a": usage]).first { $0.id == "a" })
    }

    private static func window(fraction: Double, level: StatusBarModel.Level, atRisk: Bool, pastReset: Bool = false) -> StatusBarModel.WindowRow {
        StatusBarModel.WindowRow(
            title: "Weekly limit", fraction: fraction, elapsed: 0.5, percentText: pastReset ? StatusBarModel.dash : "\(Int(fraction * 100))%",
            resetText: "", isPastReset: pastReset, level: level, atRisk: atRisk)
    }

    @Test func labelAndValueCarryBothWindowsAndTheProviderName() throws {
        let work = try Self.work(FooterModelTests.usage(five: 0.62, seven: 0.18))
        let five = try #require(work.fiveHour)
        let seven = try #require(work.sevenDay)
        #expect(AccountUsageRowText.label(work) == "Claude, Work, \(five.accessibilityLabel), \(seven.accessibilityLabel)")
        #expect(AccountUsageRowText.value(work) == "\(five.spoken); \(seven.spoken)")
        #expect(!AccountUsageRowText.isStale(five) && !AccountUsageRowText.isStale(seven))
    }

    @Test func aMissingWindowIsSpokenAsNoDataAndDrawsAnEmptyBar() throws {
        let work = try Self.work(FooterModelTests.usage(five: 0.62))
        let five = try #require(work.fiveHour)
        #expect(work.sevenDay == nil)
        #expect(AccountUsageRowText.label(work) == "Claude, Work, \(five.accessibilityLabel), Weekly limit, no data")
        #expect(AccountUsageRowText.value(work) == five.spoken)
        #expect(AccountUsageRowText.isStale(work.sevenDay))
        let weeklyOnly = try Self.work(FooterModelTests.usage(seven: 0.4))
        let seven = try #require(weeklyOnly.sevenDay)
        #expect(AccountUsageRowText.label(weeklyOnly) == "Claude, Work, 5-hour limit, no data, \(seven.accessibilityLabel)")
        #expect(AccountUsageRowText.isStale(weeklyOnly.fiveHour) && !AccountUsageRowText.isStale(seven))
    }

    @Test func noWindowSaysNoUsageYetAndAUnlabelledAccountOmitsTheName() {
        let row = FooterModelTests.rows()[0]
        #expect(AccountUsageRowText.label(row) == "Claude, no usage data yet")
        #expect(AccountUsageRowText.value(row) == "")
    }

    @Test func pastTheResetIsStalePerWindow() throws {
        let row = FooterModelTests.rows(usage: ["default": FooterModelTests.usage(five: 0.5, resetsIn: -60, seven: 0.3)])[0]
        #expect(AccountUsageRowText.isStale(row.fiveHour))
        #expect(!AccountUsageRowText.isStale(row.sevenDay))
    }

    /// The provider name shows only for a provider with nothing but its System row; the mark says the rest.
    @Test func displayLabelIsTheAccountOrALoneProvidersName() throws {
        let lone = FooterModelTests.rows(providers: [FooterModelTests.claude, FooterModelTests.codex])
        #expect(lone.map(\.displayLabel) == ["Claude", "Codex"])
        let mixed = FooterModelTests.rows(
            [FooterModelTests.account("a", label: "Work", created: 1)], providers: [FooterModelTests.claude, FooterModelTests.codex])
        #expect(mixed.map(\.displayLabel) == ["System", "Work", "Codex"])
    }

    @Test func helpNamesTheRowThenEachWindowWithItsReset() throws {
        let work = try Self.work(FooterModelTests.usage(five: 0.62, seven: 0.18))
        let five = try #require(work.fiveHour)
        let seven = try #require(work.sevenDay)
        #expect(!five.resetText.isEmpty && !seven.resetText.isEmpty)
        #expect(AccountUsageRowText.help(work) == "Claude · Work\n5-hour: 62% · \(five.resetText)\nWeekly: 18% · \(seven.resetText)")

        let lone = FooterModelTests.rows(usage: ["default": FooterModelTests.usage(five: 0.5, resetsIn: -60)])[0]
        let past = try #require(lone.fiveHour)
        #expect(AccountUsageRowText.help(lone) == "Claude\n5-hour: \(past.resetText)\nWeekly: no data")

        let empty = FooterModelTests.rows()[0]
        #expect(AccountUsageRowText.help(empty) == "Claude\n5-hour: no data\nWeekly: no data")
    }

    @Test func helpOmitsAMissingResetTime() {
        var row = FooterModelTests.rows()[0]
        row.sevenDay = Self.window(fraction: 0.4, level: .normal, atRisk: false)
        #expect(AccountUsageRowText.help(row) == "Claude\n5-hour: no data\nWeekly: 40%")
    }

    /// The bar fill's colour level: the window's own (its pace, however full); none when stale.
    @Test func fillLevelIsTheWindowsOwn() {
        #expect(AccountUsageRowText.fillLevel(Self.window(fraction: 0.97, level: .normal, atRisk: false)) == .normal)
        #expect(AccountUsageRowText.fillLevel(Self.window(fraction: 0.5, level: .warning, atRisk: true)) == .warning)
        #expect(AccountUsageRowText.fillLevel(Self.window(fraction: 0.8, level: .critical, atRisk: true)) == .critical)
        #expect(AccountUsageRowText.fillLevel(Self.window(fraction: 0.5, level: .warning, atRisk: true, pastReset: true)) == nil)
        #expect(AccountUsageRowText.fillLevel(nil) == nil)
    }
}
#endif
