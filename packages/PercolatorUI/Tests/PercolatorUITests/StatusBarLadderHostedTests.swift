#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #937: the bar draws at every width (each ladder step builds), and the narrow tasks chip is narrower than the full one.
@MainActor @Suite(.timeLimit(.minutes(1))) struct StatusBarLadderHostedTests {
    static let input: StatusBarModel.Input = {
        let settings = AgentSettings(model: "opus", effort: "high")
        let job = SlotPresentationTests.job("xcode:1", state: .running, admittedAgo: 180)
        return StatusBarModel.Input(
            agent: StatusBarModelTests.agent(settings: settings, effective: settings, context: ContextUsage(usedTokens: 68_000, windowTokens: 200_000)),
            projectDefaults: nil, catalog: StatusBarModelTests.catalog, usage: nil, accountName: "Work", limitActive: false,
            provider: FooterModelTests.claude, slot: SlotStatus(job: job, phase: .running(since: SlotPresentationTests.now.addingTimeInterval(-180))))
    }()

    private func host(_ view: some View, width: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: width))
        return window
    }

    @Test(arguments: [1000.0, 420, 330, 260, 200, 120] as [CGFloat])
    func theBarDrawsAtEveryWidth(width: CGFloat) async {
        let bar = StatusBar(input: Self.input, onPick: { _ in }, state: StatusBarState())
        let window = host(bar, width: width)
        await runMainLoop(for: 0.05)
        #expect((window.contentView?.fittingSize.height ?? 0) > 0)
        window.close()
    }

    /// #936: the limit chip is in every step (it never drops), so a bar with one draws at every width, popover anchor included.
    @Test(arguments: [1000.0, 420, 260, 120] as [CGFloat])
    func theBarWithALimitChipDrawsAtEveryWidth(width: CGFloat) async {
        var input = Self.input
        input.usage = AccountUsage(
            fiveHour: UsageWindow(utilization: 0.97, resetsAt: Date().addingTimeInterval(3600), durationMinutes: 300),
            updatedAt: Date(), plan: nil)
        input.limitActive = true
        input.limitResetsAt = Date().addingTimeInterval(1800)
        let state = StatusBarState()
        state.showsUsage = true
        let bar = StatusBar(input: input, onPick: { _ in }, state: state)
        let window = host(bar, width: width)
        await runMainLoop(for: 0.05)
        #expect((window.contentView?.fittingSize.height ?? 0) > 0)
        window.close()
    }

    @Test func theCountOnlyChipIsNarrowerThanTheFullOne() async throws {
        let model = try #require(TasksChipModel(tasks: [
            TasksChipModelTests.task("a", .running), TasksChipModelTests.task("b", .running)]))
        func width(_ compact: Bool) -> CGFloat {
            let view = NSHostingView(rootView: TasksChip(model: model, action: {}, compact: compact))
            return view.fittingSize.width
        }
        #expect(width(true) < width(false))
    }

    /// #947: the row's height never depends on what it shows (the limit chip, the critical gauge).
    @Test func theBarIsAsTallWithAChipOrACriticalGaugeAsWithout() async {
        func height(_ input: StatusBarModel.Input, showsUsage: Bool = false) async -> CGFloat {
            let window = host(StatusBar(input: input, onPick: { _ in }, state: StatusBarState()), width: 1000)
            await runMainLoop(for: 0.05)
            defer { window.close() }
            return window.contentView?.fittingSize.height ?? 0
        }
        let plain = await height(Self.input)
        var limited = Self.input
        limited.usage = AccountUsage(
            fiveHour: UsageWindow(utilization: 0.97, resetsAt: Date().addingTimeInterval(3600), durationMinutes: 300),
            updatedAt: Date(), plan: nil)
        limited.limitActive = true
        limited.limitResetsAt = Date().addingTimeInterval(1800)
        var critical = Self.input
        critical.agent = StatusBarModelTests.agent(
            settings: AgentSettings(model: "opus", effort: "high"), effective: AgentSettings(model: "opus", effort: "high"),
            context: ContextUsage(usedTokens: 195_000, windowTokens: 200_000))
        #expect(plain > 0)
        #expect(await height(limited) == plain)
        #expect(await height(critical) == plain)
        #expect(plain == ComposerMetrics.statusBarRowHeight + StatusBar.bottomGap)
    }
}
#endif
