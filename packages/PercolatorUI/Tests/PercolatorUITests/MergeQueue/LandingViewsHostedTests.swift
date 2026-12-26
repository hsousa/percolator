#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

private typealias F = LandingFixtures

/// #1607: the details beside each other or as a list, their pushed screens, and the card, drawn for real.
@MainActor @Suite(.timeLimit(.minutes(1))) struct LandingViewsHostedTests {
    private static let summary = {
        var summary = F.summary(
            .verifying, steps: [F.step(.rebase), F.step(.setup, .failed), F.step(.checks, .running, command: "make test"), F.step(.push, .stopped)],
            builds: [.init(id: "j", step: .checks, label: "swift test", state: .running), .init(id: "k", step: .setup, label: "b", state: .failed, seconds: 3, rerun: .passed)],
            commits: 7, titles: 3, newCommits: 2, notice: "main moved")
        summary.newCommits = [.init(id: "23456789abc", title: "theirs")]
        return summary
    }()

    private func model() async -> MergeQueueLogModel {
        let model = MergeQueueLogModel(request: MergeQueueLogRequest(Self.summary, title: "t"), clock: ManualClock(), next: { nil }) {
            MergeQueueLog(parts: [.init(name: "setup", text: "set up\n"), .init(name: "verify", text: "checked\n", isCut: true)], summary: Self.summary)
        }
        await model.follow()
        return model
    }

    private func host(_ view: some View, width: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: width, height: 500))
        return window
    }

    private func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        return (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    private func outputs(_ window: NSWindow) -> [String] { views(NSTextView.self, in: window.contentView).map(\.string).filter { !$0.isEmpty } }

    private func waitForOutput(_ text: String, in window: NSWindow) async {
        while !outputs(window).contains(where: { $0.contains(text) }), !Task.isCancelled { await runMainLoop(for: 0.02) }
    }

    @Test func aWideSheetShowsThePickedStepsOutputBesideTheSteps() async {
        let model = await model()
        let window = host(MergeQueueLogView(model: model) { _ in }, width: 900)
        defer { window.close() }
        await waitForOutput("checked", in: window)
        model.picked = .setup
        await waitForOutput("set up", in: window)
        #expect(!outputs(window).contains { $0.contains("checked") }, "only the picked step's")
    }

    @Test func aNarrowOneIsAListWhoseStepsPushTheirOutput() async {
        let model = await model()
        let narrow = host(NavigationStack { MergeQueueLogView(model: model) }, width: 400)
        defer { narrow.close() }
        while views(NSTableView.self, in: narrow.contentView).isEmpty, !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(outputs(narrow).isEmpty)
        let step = host(LandingRouteView(route: .step(.checks), model: model), width: 400)
        defer { step.close() }
        await waitForOutput("checked", in: step)
        for route in [LandingRoute.commits, .newCommits] {
            let list = host(LandingRouteView(route: route, model: model), width: 400)
            defer { list.close() }
            while (views(NSTableView.self, in: list.contentView).first?.numberOfRows ?? 0) == 0, !Task.isCancelled { await runMainLoop(for: 0.02) }
        }
    }

    @Test func theCardOffersDetailsOnlyWhereTheyOpen() throws {
        let card = try #require(LandingCard(F.landed))
        func height(_ open: (@MainActor (LandingSummary) -> Void)?) -> CGFloat {
            NSHostingView(rootView: LandingCardView(card: card, landing: F.landed).environment(\.openLanding, open).frame(width: 500)).fittingSize.height
        }
        #expect(height(nil) > 60 && height { _ in } > height(nil))
    }

    @Test func everyStateHasItsOwnSymbol() {
        let steps: [LandingSteps.State] = [.passed, .failed, .skipped, .stopped, .pending, .unknown]
        let builds: [LandingSummary.Build.State] = [.waiting, .passed, .failed, .ended]
        for symbols in [steps.map(\.symbol), builds.map(\.symbol) + [SlotRerun.running, .passed].map(\.symbol)] {
            #expect(Set(symbols).count == symbols.count)
            #expect(symbols.allSatisfy { $0.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) } != nil })
        }
        #expect(LandingSteps.State.running.symbol == nil && LandingSummary.Build.State.running.symbol == nil, "a spinner")
    }

    @Test func aHostThatIsAwaySaysSo() async {
        let store = DaemonStore(connector: HostFixtures.NeverConnects())
        let model = MergeQueueLogModel(request: MergeQueueLogRequest(F.landed, title: "t"), store: store)
        await model.follow()
        #expect(model.summary == F.landed && model.parts == nil && !model.isGone)
        #expect(model.steps(now: F.at).rows.map(\.kind) == [.rebase, .checks, .push])
    }
}
#endif
