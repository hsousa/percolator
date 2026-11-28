#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1071: the composer's toolbar row draws at every width (each ladder step builds), and its height never depends on
/// what it shows.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerToolbarHostedTests {
    static let input: StatusBarModel.Input = {
        let settings = AgentSettings(model: "opus", effort: "high", permissionMode: "plan")
        return StatusBarModel.Input(
            agent: StatusBarModelTests.agent(settings: settings, effective: settings, context: ContextUsage(usedTokens: 68_000, windowTokens: 200_000)),
            // No provider: Claude's built-in models, efforts and usage windows, so every menu draws.
            projectDefaults: nil, catalog: StatusBarModelTests.catalog, usage: nil, accountName: "Work", limitActive: false)
    }()

    static var limited: StatusBarModel.Input {
        var input = Self.input
        input.usage = AccountUsage(
            fiveHour: UsageWindow(utilization: 0.97, resetsAt: Date().addingTimeInterval(3600), durationMinutes: 300),
            updatedAt: Date(), plan: nil)
        input.limitActive = true
        input.limitResetsAt = Date().addingTimeInterval(1800)
        return input
    }

    static func toolbar(_ input: StatusBarModel.Input = input, state: StatusBarState = StatusBarState(), tasks: Int = 0) -> ComposerToolbar {
        ComposerToolbar(input: input, onPick: { _ in }, state: state, runningTasks: { tasks }, onOpenTasks: {})
    }

    private func host(_ view: some View, width: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: width))
        return window
    }

    private func height(_ toolbar: ComposerToolbar, width: CGFloat = 1000) async -> CGFloat {
        let window = host(toolbar, width: width)
        await runMainLoop(for: 0.05)
        defer { window.close() }
        return window.contentView?.fittingSize.height ?? 0
    }

    @Test(arguments: [1000.0, 420, 330, 260, 200, 120] as [CGFloat])
    func theRowDrawsAtEveryWidth(width: CGFloat) async {
        #expect(await height(Self.toolbar(tasks: 2), width: width) > 0)
    }

    /// #936: a limit in force never drops, so a row with its chip draws at every width, popover anchor included.
    @Test(arguments: [1000.0, 420, 260, 120] as [CGFloat])
    func theRowWithALimitChipDrawsAtEveryWidth(width: CGFloat) async {
        let state = StatusBarState()
        state.showsUsage = true
        #expect(await height(Self.toolbar(Self.limited, state: state), width: width) > 0)
    }

    /// #947: the row's height never depends on what it shows (the limit chip, the critical gauge, the tasks badge).
    @Test func theRowIsAsTallWithAChipACriticalGaugeOrTasksAsWithout() async {
        let plain = await height(Self.toolbar())
        var critical = Self.input
        critical.agent = StatusBarModelTests.agent(
            settings: AgentSettings(model: "opus", effort: "high"), effective: AgentSettings(model: "opus", effort: "high"),
            context: ContextUsage(usedTokens: 195_000, windowTokens: 200_000))
        #expect(plain == ComposerMetrics.statusBarRowHeight)
        #expect(await height(Self.toolbar(Self.limited)) == plain)
        #expect(await height(Self.toolbar(critical)) == plain)
        #expect(await height(Self.toolbar(tasks: 3)) == plain)
    }

    /// The bubble with its toolbar row draws idle and mid-turn (Stop, Send beside it with text) at every width: the
    /// buttons never go, so even the narrowest bubble keeps a row.
    @Test(arguments: [false, true], [900.0, 300, 160] as [CGFloat])
    func theBubbleDrawsIdleAndMidTurn(turn: Bool, width: CGFloat) async {
        let session = AgentSession(agent: ComposerWiringTests.agent, source: { nil })
        let composer = Composer(
            session: session, isTurnActive: turn, focus: .constant(false), initialText: turn ? "queued" : "",
            toolbar: Self.toolbar(tasks: 1), model: ComposerModel())
        let window = host(composer, width: width)
        await runMainLoop(for: 0.05)
        defer { window.close() }
        #expect((window.contentView?.fittingSize.height ?? 0) >= ComposerMetrics.buttonSide)
    }

    /// Inside the composer the toolbar is rebuilt on every keystroke: it compares by its data (never its closures), so
    /// `.equatable()` skips its body until something it shows changes.
    @Test func theToolbarComparesByWhatItShowsNotItsClosures() {
        let state = StatusBarState()
        func toolbar(_ input: StatusBarModel.Input = Self.input, state: StatusBarState = state, tasks: Bool = true,
                     clear: Bool = true) -> ComposerToolbar {
            let running: (@MainActor () -> Int)? = tasks ? { @MainActor in 1 } : nil
            return ComposerToolbar(
                input: input, context: { nil }, onPick: { _ in }, state: state, runningTasks: running,
                onOpenTasks: tasks ? {} : nil,
                contextActions: ContextActions(
                    providerListsCommands: true, known: [], canClear: clear, disabled: nil, isTurnActive: false,
                    compact: {}, clear: {}))
        }
        #expect(toolbar() == toolbar(), "fresh closures, same data")
        #expect(toolbar() != toolbar(Self.limited))
        #expect(toolbar() != toolbar(state: StatusBarState()), "another agent's state")
        #expect(toolbar() != toolbar(tasks: false))
        #expect(toolbar() != toolbar(clear: false))
    }

    /// The compact step is narrower than the full one, so the ladder has somewhere to go.
    @Test func theCompactSettingsAreNarrowerThanTheFullOnes() {
        let model = StatusBarModel(Self.input, now: .now)
        func width(_ step: ComposerToolbarLadder) -> CGFloat {
            let label = HStack {
                StatusMenuLabel(text: step.compactsSettings ? model.mergedSettingsLabel : model.modelLabel)
                if !step.compactsSettings { StatusMenuLabel(text: model.effortLabel) }
                StatusMenuLabel(text: model.modeLabel, symbol: step.compactsSettings ? StatusBarModel.modeSymbol(model.checkedMode) : nil)
            }
            return NSHostingView(rootView: label.fixedSize()).fittingSize.width
        }
        #expect(width(.glyphSettings) < width(.full))
    }
}
#endif
