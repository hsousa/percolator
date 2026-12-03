import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorMCPKit

/// The browser navigation tools' bounds (#318): a failed mark ends the call, a refused page read is the daemon's error
/// (#1240: no site gate, so nothing is read as a redirect), and a total past `toolDeadline` ends the call with a wait line.
@Suite(.timeLimit(.minutes(1))) struct BrowserNavigationDeadlineTests {
    typealias T = BrowserPageToolsTests
    typealias N = BrowserNavigationToolsTests

    static func harness(_ context: FakeToolContext, clock: ManualClock, timeout: Duration = BrowserNavigationTools.loadTimeout,
                        deadline: Duration = BrowserNavigationTools.toolDeadline) -> MCPHarness {
        MCPHarness(registry: ToolRegistry(BrowserNavigationTools.make(clock: clock, timeout: timeout, deadline: deadline)), context: context)
    }

    /// Mark fails with `markError`; state reads walk `states` (the last repeats).
    static func context(markError: ToolError, states: [JSONValue]) async -> FakeToolContext {
        let counter = NavCallCounter()
        let context = FakeToolContext(tabs: [BrowserTab(id: T.tab, url: "https://a.test/")])
        await context.respondToCDP { call in
            if call.params?["expression"]?.stringValue == BrowserPage.markScript { throw markError }
            return T.evaluated(states[min(counter.next() - 1, states.count - 1)])
        }
        return context
    }

    static let arguments = #"{\#(T.tabArgument), "url": "https://b.test/"}"#

    /// An older daemon's site refusal (26.1 still gates) is no longer special: verbatim, with its code, and it fails the call.
    @Test func anOlderDaemonsSiteRefusalOnTheMarkFailsTheCallVerbatim() async throws {
        let refusal = DaemonSession.toolError(for: ProtocolError(code: .approvalRequired, message: "Approve a.test in Percolator"))
        #expect(refusal.message == "Approve a.test in Percolator" && refusal.code == .approvalRequired)
        let context = await Self.context(markError: refusal, states: [N.state(fresh: true, ready: "complete")])
        let harness = Self.harness(context, clock: ManualClock())
        let answer = await harness.callTool(id: 1, "browser_navigate", arguments: Self.arguments)
        #expect(answer.isError == true)
        #expect(answer.text == "Approve a.test in Percolator")
        #expect(await context.pageCalls.isEmpty, "nothing navigated")
        await harness.finish()
    }

    @Test func aMarkFailingAnyOtherWayStillEndsTheCall() async throws {
        let context = await Self.context(markError: ToolError("takeover"), states: [N.state(fresh: true, ready: "complete")])
        let harness = Self.harness(context, clock: ManualClock())
        let answer = await harness.callTool(id: 1, "browser_navigate", arguments: Self.arguments)
        #expect(answer.isError == true)
        #expect(await context.pageCalls.isEmpty)
        await harness.finish()
    }

    @Test func aRefusedPageReadDuringTheLoadPollsIsAnError() async throws {
        let counter = NavCallCounter()
        let context = FakeToolContext(tabs: [BrowserTab(id: T.tab, url: "https://a.test/")])
        await context.respondToCDP { call in
            if call.params?["expression"]?.stringValue == BrowserPage.markScript { return T.evaluated(.bool(true)) }
            if counter.next() == 1 { return T.evaluated(N.state(fresh: false, ready: "complete", url: "https://a.test/")) }
            throw ToolError("The browser isn't available", code: .browserUnavailable)
        }
        let clock = ManualClock()
        let harness = Self.harness(context, clock: clock)
        async let result = harness.callTool(id: 1, "browser_navigate", arguments: Self.arguments)
        await N.tick(clock, 1)
        let answer = await result
        #expect(answer.isError == true)
        #expect(answer.text == "The browser isn't available")
        await harness.finish()
    }

    @Test func slowPollsNeverStretchTheToolPastItsDeadline() async throws {
        // Every state read takes 20 s (a slow daemon); the load timeout is out of the way: the 50 s deadline rules.
        let context = FakeToolContext(tabs: [BrowserTab(id: T.tab, url: "https://a.test/")])
        let clock = ManualClock()
        await context.respondToCDP { call in
            call.params?["expression"]?.stringValue == BrowserPage.markScript
                ? T.evaluated(.bool(true)) : T.evaluated(N.state(fresh: true, ready: "loading", url: "https://b.test/"))
        }
        await context.delayCDP { call in
            if call.params?["expression"]?.stringValue == BrowserPage.pageStateScript { try await clock.sleep(for: .seconds(20)) }
        }
        let harness = Self.harness(context, clock: clock, timeout: .seconds(600))
        let start = clock.now
        let finished = Atomic<Bool>(false)
        let call = Task {
            let answer = await harness.callTool(id: 1, "browser_navigate", arguments: Self.arguments)
            finished.store(true, ordering: .sequentiallyConsistent)
            return answer
        }
        while !finished.load(ordering: .sequentiallyConsistent) {
            if clock.sleeperCount > 0 {
                clock.advance(by: .seconds(1))
                // Real pause: the tool must get to react to a fired sleeper before the next virtual second, or a loaded
                // machine lets this loop run the clock far past the deadline before the tool's task is scheduled (#337).
                try await Task.sleep(for: .milliseconds(2))
            } else {
                await Task.yield()
            }
        }
        let answer = await call.value
        // Slack for the task hop after the deadline fires; stretching by a 20 s poll would overshoot by 10 s or more.
        #expect(start.duration(to: clock.now) <= BrowserNavigationTools.toolDeadline + .seconds(4))
        #expect(BrowserNavigationTools.toolDeadline == .seconds(50))
        #expect(answer.isError == false, "\(answer.text ?? "")")
        #expect(answer.text == BrowserNavigationTools.deadlineLine)
        await harness.finish()
    }

    @Test func theLoadWaitIsClampedToWhatIsLeftOfTheToolDeadline() async throws {
        // Reads are instant but the page never finishes loading: with a 2 s deadline under the 15 s load timeout the deadline ends it.
        let context = await N.context(states: [N.state(fresh: true, ready: "loading")])
        let clock = ManualClock()
        let harness = Self.harness(context, clock: clock, deadline: .seconds(2))
        async let result = harness.callTool(id: 1, "browser_navigate", arguments: Self.arguments)
        await N.tick(clock, 8)
        let answer = await result
        #expect(answer.isError == false, "\(answer.text ?? "")")
        #expect(answer.text == BrowserNavigationTools.deadlineLine)
        #expect(answer.text?.contains("Percolator") == false, "no approval to ask for")
        await harness.finish()
    }
}
