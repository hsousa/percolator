import Foundation
import PercolatorProtocol
import Synchronization
import Testing

@testable import PercolatorCore

/// `lsof` stand-in: answers with the current scripted output (or failure) and counts runs.
private final class FakeLsof: CommandRunning {
    struct State {
        var output: Result<CommandResult, any Error> = .success(CommandResult(status: 1, stdout: "", stderr: ""))
        var runs = 0
        var arguments: [String] = []
        var finished = 0
        var holdNext = false
        var released = false
        var waiting: CheckedContinuation<Void, Never>?
    }

    let state = Mutex(State())

    var runs: Int { state.withLock { $0.runs } }
    var finished: Int { state.withLock { $0.finished } }

    /// The next run captures its output, then blocks until `release()`.
    func holdNext() { state.withLock { $0.holdNext = true } }

    func release() {
        let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
            let waiting = state.waiting
            state.waiting = nil
            if waiting == nil { state.released = true }
            return waiting
        }
        waiting?.resume()
    }

    func listening(_ stdout: String) { state.withLock { $0.output = .success(CommandResult(status: 0, stdout: stdout, stderr: "")) } }
    func failing(_ error: any Error) { state.withLock { $0.output = .failure(error) } }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        let (output, held) = state.withLock { state in
            state.runs += 1
            state.arguments = arguments
            let held = state.holdNext
            state.holdNext = false
            return (state.output, held)
        }
        if held {
            await withCheckedContinuation { continuation in
                let resumeNow = state.withLock { state -> Bool in
                    if state.released {
                        state.released = false
                        return true
                    }
                    state.waiting = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
        state.withLock { $0.finished += 1 }
        return try output.get()
    }
}

private final class RootsBox: Sendable {
    let roots: Mutex<[SessionID: [SessionRoot]]>
    init(_ roots: [SessionID: [SessionRoot]]) { self.roots = Mutex(roots) }
    func set(_ new: [SessionID: [SessionRoot]]) { roots.withLock { $0 = new } }
    func get() -> [SessionID: [SessionRoot]] { roots.withLock { $0 } }
}

@Suite(.timeLimit(.minutes(1))) struct PortDiscoveryTests {
    private let host = HostID(rawValue: "h")
    private func session(_ name: String) -> SessionID { SessionID(host: host, local: name) }
    private func terminal(_ name: String) -> ServerSource { .terminal(TerminalID(host: host, local: name)) }

    /// Session `s1` roots at pid 10 (terminal t1), `s2` at pid 20 (terminal t2); 11 is under 10, 21 under 20.
    private let tree = ProcessTree(parent: [10: 1, 11: 10, 20: 1, 21: 20])

    private func server(_ port: Int, pid: Int32, _ source: ServerSource, name: String = "node") -> DiscoveredServer {
        DiscoveredServer(port: port, url: "http://localhost:\(port)", processName: name, pid: pid, source: source)
    }

    private func make(_ lsof: FakeLsof, _ box: RootsBox, clock: ManualClock) -> PortDiscovery {
        let tree = tree
        return PortDiscovery(runner: lsof, roots: { box.get() }, tree: { tree }, clock: clock)
    }

    private func defaultRoots() -> RootsBox {
        RootsBox([
            session("s1"): [SessionRoot(pid: 10, source: terminal("t1"))],
            session("s2"): [SessionRoot(pid: 20, source: terminal("t2"))],
        ])
    }

    /// Advances one interval and waits until the scan it triggers ran and the loop sleeps again.
    private func tick(_ clock: ManualClock, _ lsof: FakeLsof) async {
        let before = lsof.runs
        await clock.waitForSleepers()
        clock.advance(by: .seconds(3))
        #expect(await pollUntil { lsof.runs > before })
        await clock.waitForSleepers()
    }

    @Test func noScanWithoutSubscribers() async {
        let lsof = FakeLsof(), clock = ManualClock()
        _ = make(lsof, defaultRoots(), clock: clock)
        clock.advance(by: .seconds(30))
        #expect(lsof.runs == 0)
        #expect(clock.sleeperCount == 0)
    }

    @Test func firstSubscribeScansImmediately() async throws {
        let lsof = FakeLsof(), clock = ManualClock()
        lsof.listening("p11\ncvite\nn127.0.0.1:5173\n")
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let sub = await discovery.subscribe(session("s1"))
        #expect(lsof.runs == 1)
        #expect(lsof.state.withLock { $0.arguments } == ["-nP", "-w", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"])
        #expect(sub.snapshot == PortsSnapshot(sessionID: session("s1"), servers: [server(5173, pid: 11, terminal("t1"), name: "vite")]))
        await discovery.unsubscribe(sub.id)
    }

    @Test func pollsWhileSubscribedAndStopsAfterUnsubscribe() async {
        let lsof = FakeLsof(), clock = ManualClock()
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let sub = await discovery.subscribe(session("s1"))
        await tick(clock, lsof)
        #expect(lsof.runs == 2)
        await discovery.unsubscribe(sub.id)
        #expect(await pollUntil { clock.sleeperCount == 0 })
        clock.advance(by: .seconds(30))
        #expect(lsof.runs == 2)
    }

    @Test func streamTerminationStopsPolling() async {
        let lsof = FakeLsof(), clock = ManualClock()
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let sub = await discovery.subscribe(session("s1"))
        await clock.waitForSleepers()
        let reader = Task { for await _ in sub.events {} }
        reader.cancel()  // Cancelling the iterating task terminates the stream.
        await reader.value
        #expect(await pollUntil { clock.sleeperCount == 0 })
        clock.advance(by: .seconds(30))
        #expect(lsof.runs == 1)
    }

    @Test func pushesOnlyOnChangeIncludingToEmpty() async {
        let lsof = FakeLsof(), clock = ManualClock()
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let sub = await discovery.subscribe(session("s1"))
        #expect(sub.snapshot.servers.isEmpty)
        var events = sub.events.makeAsyncIterator()

        lsof.listening("p11\ncnode\nn*:3000\n")
        await tick(clock, lsof)
        #expect(await events.next()?.servers == [server(3000, pid: 11, terminal("t1"))])

        // Unchanged scan: nothing pushed (ending the stream next must yield nil, not a buffered duplicate).
        let keeper = await discovery.subscribe(session("s2"))
        await tick(clock, lsof)
        await discovery.unsubscribe(sub.id)
        #expect(await events.next() == nil)

        // The process goes away: an empty list is pushed.
        let again = await discovery.subscribe(session("s1"))
        #expect(again.snapshot.servers.map(\.port) == [3000])
        var next = again.events.makeAsyncIterator()
        lsof.listening("")
        await tick(clock, lsof)
        #expect(await next.next() == PortsSnapshot(sessionID: session("s1"), servers: []))
        await discovery.unsubscribe(again.id)
        await discovery.unsubscribe(keeper.id)
    }

    @Test func subscribeUnknownSessionIsEmpty() async {
        let lsof = FakeLsof(), clock = ManualClock()
        lsof.listening("p11\ncnode\nn*:3000\n")
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let sub = await discovery.subscribe(session("zz"))
        #expect(sub.snapshot == PortsSnapshot(sessionID: session("zz"), servers: []))
        await discovery.unsubscribe(sub.id)
    }

    @Test func laterSessionGetsLastScanWithoutExtraRun() async {
        let lsof = FakeLsof(), clock = ManualClock()
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let one = await discovery.subscribe(session("s1"))
        lsof.listening("p21\ncbun\nn*:4000\n")
        await tick(clock, lsof)
        #expect(lsof.runs == 2)
        let two = await discovery.subscribe(session("s2"))
        #expect(lsof.runs == 2)
        #expect(two.snapshot.servers == [server(4000, pid: 21, terminal("t2"), name: "bun")])
        await discovery.unsubscribe(one.id)
        await discovery.unsubscribe(two.id)
    }

    @Test func concurrentSubscribesShareFirstScan() async {
        let lsof = FakeLsof(), clock = ManualClock()
        lsof.listening("p11\ncnode\nn*:3000\n")
        lsof.holdNext()
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let a = Task { await discovery.subscribe(session("s1")) }
        let b = Task { await discovery.subscribe(session("s1")) }
        #expect(await pollUntil { lsof.runs == 1 })
        lsof.release()
        let (first, second) = await (a.value, b.value)
        #expect(lsof.runs == 1)
        #expect(first.snapshot == second.snapshot)
        #expect(first.snapshot.servers.map(\.port) == [3000])
        await discovery.unsubscribe(first.id)
        await discovery.unsubscribe(second.id)
    }

    @Test func unsubscribeWhileAnotherSubscribeJoinsKeepsPolling() async {
        let lsof = FakeLsof(), clock = ManualClock()
        lsof.listening("p21\ncbun\nn*:4000\n")
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let a = await discovery.subscribe(session("s1"))
        let gate = Gate()
        await discovery.setAfterFirstScan { await gate.wait() }
        let b = Task { await discovery.subscribe(session("s2")) }
        #expect(await pollUntil { await discovery.joiningCount == 1 && gate.entered == 1 })

        // The only registered subscriber leaves while `b` is still joining: polling must go on.
        await discovery.unsubscribe(a.id)
        await tick(clock, lsof)
        #expect(lsof.runs == 2)

        gate.open()
        let joined = await b.value
        #expect(await discovery.joiningCount == 0)
        #expect(joined.snapshot.servers == [server(4000, pid: 21, terminal("t2"), name: "bun")])
        await discovery.unsubscribe(joined.id)
        #expect(await pollUntil { clock.sleeperCount == 0 })
    }

    @Test func staleScanAfterRestartIsDiscarded() async {
        let lsof = FakeLsof(), clock = ManualClock()
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let first = await discovery.subscribe(session("s1"))
        await clock.waitForSleepers()

        // Old run: a tick's scan sees port 3000 but its lsof call is still in flight when polling stops.
        lsof.listening("p11\ncnode\nn*:3000\n")
        lsof.holdNext()
        clock.advance(by: .seconds(3))
        #expect(await pollUntil { lsof.runs == 2 })
        await discovery.unsubscribe(first.id)

        // New run sees port 4000.
        lsof.listening("p11\ncnode\nn*:4000\n")
        let second = await discovery.subscribe(session("s1"))
        #expect(second.snapshot.servers.map(\.port) == [4000])
        var events = second.events.makeAsyncIterator()

        lsof.release()
        #expect(await pollUntil { lsof.finished == 3 })
        await tick(clock, lsof)  // A leaked 3000 would now differ from 4000 and be pushed.
        await discovery.unsubscribe(second.id)
        #expect(await events.next() == nil)
    }

    @Test func lsofFailureKeepsLastAndRetries() async {
        let lsof = FakeLsof(), clock = ManualClock()
        lsof.listening("p11\ncnode\nn*:3000\n")
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let sub = await discovery.subscribe(session("s1"))
        var events = sub.events.makeAsyncIterator()

        lsof.failing(CommandTimedOut(timeout: .seconds(5)))
        await tick(clock, lsof)
        lsof.state.withLock { $0.output = .success(CommandResult(status: 2, stdout: "", stderr: "lsof: boom")) }
        await tick(clock, lsof)
        // A late subscriber still sees the last good list.
        let late = await discovery.subscribe(session("s1"))
        #expect(late.snapshot.servers.map(\.port) == [3000])

        lsof.listening("p11\ncnode\nn*:3000\nn*:3001\n")
        await tick(clock, lsof)
        #expect(await events.next()?.servers.map(\.port) == [3000, 3001])
        await discovery.unsubscribe(sub.id)
        await discovery.unsubscribe(late.id)
    }

    @Test func twoSubscribersSameSessionBothReceive() async {
        let lsof = FakeLsof(), clock = ManualClock()
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let first = await discovery.subscribe(session("s1"))
        let second = await discovery.subscribe(session("s1"))
        #expect(lsof.runs == 1)
        var a = first.events.makeAsyncIterator(), b = second.events.makeAsyncIterator()
        lsof.listening("p11\ncnode\nn*:3000\n")
        await tick(clock, lsof)
        #expect(await a.next()?.servers.map(\.port) == [3000])
        #expect(await b.next()?.servers.map(\.port) == [3000])

        // One leaving keeps polling for the other.
        await discovery.unsubscribe(first.id)
        lsof.listening("")
        await tick(clock, lsof)
        #expect(await b.next()?.servers == [])
        await discovery.unsubscribe(second.id)
    }

    @Test func sessionsOnlyGetTheirOwnServers() async {
        let lsof = FakeLsof(), clock = ManualClock()
        lsof.listening("p11\ncnode\nn*:3000\np21\ncbun\nn*:4000\n")
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let one = await discovery.subscribe(session("s1"))
        let two = await discovery.subscribe(session("s2"))
        #expect(one.snapshot.servers == [server(3000, pid: 11, terminal("t1"))])
        #expect(two.snapshot.servers == [server(4000, pid: 21, terminal("t2"), name: "bun")])

        var a = one.events.makeAsyncIterator(), b = two.events.makeAsyncIterator()
        // Only s2 changes: s1's stream stays quiet (its next element is the termination).
        lsof.listening("p11\ncnode\nn*:3000\n")
        await tick(clock, lsof)
        #expect(await b.next()?.servers == [])
        await discovery.unsubscribe(one.id)
        #expect(await a.next() == nil)
        await discovery.unsubscribe(two.id)
    }

    @Test func removedSessionRootsPushEmpty() async {
        let lsof = FakeLsof(), clock = ManualClock()
        lsof.listening("p11\ncnode\nn*:3000\n")
        let box = defaultRoots()
        let discovery = make(lsof, box, clock: clock)
        let sub = await discovery.subscribe(session("s1"))
        #expect(sub.snapshot.servers.map(\.port) == [3000])
        var events = sub.events.makeAsyncIterator()
        box.set([session("s2"): [SessionRoot(pid: 20, source: terminal("t2"))]])
        await tick(clock, lsof)
        #expect(await events.next()?.servers == [])
        await discovery.unsubscribe(sub.id)
    }

    @Test func resubscribeAfterStopScansAgain() async {
        let lsof = FakeLsof(), clock = ManualClock()
        lsof.listening("p11\ncnode\nn*:3000\n")
        let discovery = make(lsof, defaultRoots(), clock: clock)
        let first = await discovery.subscribe(session("s1"))
        await discovery.unsubscribe(first.id)
        lsof.listening("p11\ncnode\nn*:3001\n")
        let again = await discovery.subscribe(session("s1"))
        #expect(lsof.runs == 2)
        #expect(again.snapshot.servers.map(\.port) == [3001])
        await discovery.unsubscribe(again.id)
    }
}
