import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// A `sleep` the test ends by hand, per duration (the model sleeps for its startup timeout and its
/// orphan checks). A cancelled sleeper ends at once (throwing `CancellationError`), so nothing is left suspended.
final class ManualSleep: Sendable {
    private struct Waiter {
        let duration: Duration
        let continuation: CheckedContinuation<Void, Never>
    }

    private let state = Mutex<(next: Int, waiters: [Int: Waiter])>((0, [:]))

    var sleeper: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            let id = state.withLock { state -> Int in
                state.next += 1
                return state.next
            }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let resumeNow = state.withLock { state -> Bool in
                        // Cancelled before it got here: the handler found nothing to resume.
                        if Task.isCancelled { return true }
                        state.waiters[id] = Waiter(duration: duration, continuation: continuation)
                        return false
                    }
                    if resumeNow { continuation.resume() }
                }
            } onCancel: {
                state.withLock { $0.waiters.removeValue(forKey: id) }?.continuation.resume()
            }
            try Task.checkCancellation()
        }
    }

    func pending(_ duration: Duration) -> Int { state.withLock { $0.waiters.values.filter { $0.duration == duration }.count } }

    func release(_ duration: Duration) {
        let due = state.withLock { state -> [Waiter] in
            let due = state.waiters.filter { $0.value.duration == duration }
            for id in due.keys { state.waiters.removeValue(forKey: id) }
            return Array(due.values)
        }
        for waiter in due { waiter.continuation.resume() }
    }
}

/// A daemon link whose `daemon.shutdown` answer the test picks.
final class ShutdownLink: DaemonLink, Sendable {
    let welcome: Welcome
    let events: AsyncStream<SequencedEvent>
    private let continuation: AsyncStream<SequencedEvent>.Continuation
    private let state = Mutex<(seq: UInt64, requests: [Request], answer: Response, noticeFirst: Bool)>((0, [], .accepted, false))
    private let closed: AsyncStream<Void>
    private let closedContinuation: AsyncStream<Void>.Continuation

    init(daemonVersion: String = "test") {
        welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: daemonVersion, hostID: HostID(rawValue: "mac"),
            snapshot: Snapshot(projects: [], sessions: []), seq: 0
        )
        (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        (closed, closedContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// A quit is answered as a real daemon may: the `daemon.stopping` notice goes out first, and the answer never
    /// arrives because the client closes the link (the request fails with `connectionClosed`).
    var noticeBeforeAnswer: Bool {
        get { state.withLock { $0.noticeFirst } }
        set { state.withLock { $0.noticeFirst = newValue } }
    }

    var shutdowns: [Request] {
        state.withLock { $0.requests.filter { if case .daemonShutdown = $0 { true } else { false } } }
    }

    func answerShutdown(_ response: Response) { state.withLock { $0.answer = response } }

    func send(_ event: Event) {
        let seq = state.withLock { state -> UInt64 in
            state.seq += 1
            return state.seq
        }
        continuation.yield(SequencedEvent(seq: seq, event: event))
    }

    /// The connection is lost (the daemon went away).
    func drop() { continuation.finish() }

    func request(_ request: Request) async throws -> Response {
        state.withLock { $0.requests.append(request) }
        switch request {
        case .deviceList: return .devices([])
        case .remoteStatus: return .remoteStatus(RemoteStatus(enabled: false, listening: [], connections: 0))
        case .daemonShutdown:
            guard noticeBeforeAnswer else { return state.withLock { $0.answer } }
            send(.daemonStopping(DaemonStopping(restart: false)))
            for await _ in closed {}
            throw ClientError.connectionClosed
        default: return .accepted
        }
    }

    func close() async {
        continuation.finish()
        closedContinuation.finish()
    }
}

/// Hands out `link` once; later connects fail, like a daemon that went away.
final class ShutdownConnector: DaemonConnecting, Sendable {
    private let link: Mutex<ShutdownLink?>
    init(link: ShutdownLink) { self.link = Mutex(link) }

    func connect() async throws -> any DaemonLink {
        guard let link = link.withLock({ value -> ShutdownLink? in defer { value = nil }; return value }) else {
            throw ClientError.connectionClosed
        }
        return link
    }
}

/// Hands out `first` at once and `second` only after `allowSecond()`: a daemon that drops and comes back later.
final class ReconnectConnector: DaemonConnecting, Sendable {
    private let links: Mutex<[ShutdownLink]>
    private let gate: AsyncStream<Void>
    private let gateContinuation: AsyncStream<Void>.Continuation

    init(first: ShutdownLink, second: ShutdownLink) {
        links = Mutex([first, second])
        (gate, gateContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    func allowSecond() { gateContinuation.yield() }

    func connect() async throws -> any DaemonLink {
        let isSecond = links.withLock { $0.count == 1 }
        if isSecond {
            for await _ in gate { break }
        }
        guard let link = links.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw ClientError.connectionClosed }
        return link
    }
}

/// Refuses the first `mismatches` hellos with a version mismatch, then hands out `link` (the daemon took the socket).
/// With no `link`, every later dial fails as with no daemon on the socket.
final class MismatchThenConnects: DaemonConnecting, Sendable {
    let details: VersionMismatch?
    let mismatches: Int
    let link: ShutdownLink?
    private let count = Mutex(0)

    init(details: VersionMismatch?, mismatches: Int, link: ShutdownLink?) {
        self.details = details
        self.mismatches = mismatches
        self.link = link
    }

    var attempts: Int { count.withLock { $0 } }

    func connect() async throws -> any DaemonLink {
        let attempt = count.withLock { count -> Int in
            count += 1
            return count
        }
        if attempt <= mismatches { throw ProtocolError(code: .versionMismatch, message: "protocol differs", mismatch: details) }
        guard let link else { throw ClientError.connectionClosed }
        return link
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct MenuBarHelperModelTests {
    final class Recorder {
        var prompts: [DaemonActionPrompt] = []
        var failures: [String] = []
        var logged: [String] = []
        var terminated = 0
        var shutDownAnswer = false
        var parent: pid_t = 501
        var answer: DaemonActionPrompt.Choice = .whenIdle
    }

    private func model(_ connector: any DaemonConnecting, recorder: Recorder, sleep: ManualSleep) -> MenuBarHelperModel {
        MenuBarHelperModel(
            store: DaemonStore(connector: connector, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))),
            effects: MenuBarHelperModel.Effects(
                confirm: { recorder.prompts.append($0); return recorder.answer },
                showFailure: { recorder.failures.append($0) },
                terminate: { recorder.terminated += 1 },
                parentPID: { recorder.parent },
                sleep: sleep.sleeper
            )
        )
    }

    private func connected(_ recorder: Recorder, sleep: ManualSleep = ManualSleep()) async -> (MenuBarHelperModel, ShutdownLink) {
        let link = ShutdownLink()
        let model = model(ShutdownConnector(link: link), recorder: recorder, sleep: sleep)
        model.start()
        _ = await HostScopeFixtures.eventually { model.isConnected }
        return (model, link)
    }

    @Test(arguments: [DaemonActionPrompt.Action.restart, .quit])
    func eachActionAsksFirstAndCancellingSendsNothing(action: DaemonActionPrompt.Action) async {
        let recorder = Recorder()
        recorder.answer = .cancel
        let (model, link) = await connected(recorder)
        #expect(model.isConnected)
        if action == .restart { await model.restartDaemon() } else { await model.quitDaemon() }
        #expect(recorder.prompts == [DaemonActionPrompt(action: action, work: LiveWork(runningTerminals: 0, busyAgents: 0))])
        #expect(link.shutdowns.isEmpty)
        #expect(recorder.failures.isEmpty)
        #expect(recorder.terminated == 0)
        await model.store.stop()
    }

    @Test(arguments: [
        (DaemonActionPrompt.Action.restart, DaemonActionPrompt.Choice.whenIdle, true), (.quit, .whenIdle, false),
        (.restart, .now, true), (.quit, .now, false),
    ])
    func aConfirmedActionSendsTheRequest(action: DaemonActionPrompt.Action, choice: DaemonActionPrompt.Choice, restart: Bool) async {
        let recorder = Recorder()
        recorder.answer = choice
        let (model, link) = await connected(recorder)
        if action == .restart { await model.restartDaemon() } else { await model.quitDaemon() }
        #expect(recorder.prompts.map(\.action) == [action])
        // The default waits for idle agents (#494); "now" stops at once.
        let whenIdle: Bool? = choice == .whenIdle ? true : nil
        #expect(link.shutdowns == [.daemonShutdown(DaemonShutdownParams(restart: restart, whenIdle: whenIdle))])
        #expect(recorder.failures.isEmpty)
        await model.store.stop()
    }

    @Test func theStatusLineShowsTheConnectedDaemonsVersionAndProtocol() async {
        let (model, link) = await connected(Recorder())
        #expect(model.statusLine == .connected(version: link.welcome.daemonVersion, protocolVersion: link.welcome.protocolVersion))
        await model.store.stop()
    }

    @Test func theStatusLineReadsReconnectingBeforeTheDaemonAnswers() async {
        let model = model(HostScopeFixtures.NeverConnects(), recorder: Recorder(), sleep: ManualSleep())
        model.start()
        #expect(model.statusLine == .reconnecting)
        await model.store.stop()
    }

    @Test func theStatusLineFollowsTheLinkAcrossAReconnect() async {
        let first = ShutdownLink(daemonVersion: "1.0.0")
        let second = ShutdownLink(daemonVersion: "2.0.0")
        let connector = ReconnectConnector(first: first, second: second)
        let model = MenuBarHelperModel(
            store: DaemonStore(connector: connector, backoff: Backoff(initial: .milliseconds(10), maximum: .milliseconds(10))),
            effects: MenuBarHelperModel.Effects(
                confirm: { _ in .whenIdle }, showFailure: { _ in }, terminate: {}, parentPID: { 501 },
                sleep: ManualSleep().sleeper)
        )
        model.start()
        #expect(await HostScopeFixtures.eventually { model.isConnected })
        #expect(model.statusLine == .connected(version: "1.0.0", protocolVersion: first.welcome.protocolVersion))
        first.drop()
        #expect(await HostScopeFixtures.eventually { !model.isConnected })
        #expect(model.statusLine == .reconnecting)
        connector.allowSecond()
        #expect(await HostScopeFixtures.eventually { model.isConnected })
        #expect(model.statusLine == .connected(version: "2.0.0", protocolVersion: second.welcome.protocolVersion))
        await model.store.stop()
    }

    @Test func aRefusedRequestShowsWhy() async {
        let recorder = Recorder()
        let (model, link) = await connected(recorder)
        link.answerShutdown(.failure(ProtocolError(code: .invalidRequest, message: "no")))
        await model.quitDaemon()
        #expect(recorder.failures == ["The daemon rejected the request. (no)"])
        #expect(recorder.terminated == 0)
        #expect(!model.isQuitting)
        await model.store.stop()
    }

    @Test func aRequestWithNoConnectionShowsWhy() async {
        let recorder = Recorder()
        let model = model(HostScopeFixtures.NeverConnects(), recorder: recorder, sleep: ManualSleep())
        model.start()
        // Not connected: the daemon's work is unknown, and the request can't be sent.
        await model.restartDaemon()
        #expect(recorder.prompts == [DaemonActionPrompt(action: .restart, work: nil)])
        #expect(recorder.failures == ["The connection to the daemon was lost."])
        await model.store.stop()
    }

    @Test func theHelperQuitsWhenTheDaemonQuits() async {
        let recorder = Recorder()
        let (model, link) = await connected(recorder)
        link.send(.daemonStopping(DaemonStopping(restart: false)))
        #expect(await HostScopeFixtures.eventually { recorder.terminated == 1 })
        #expect(model.isQuitting)
    }

    @Test func aRestartNoticeKeepsTheHelperAndHidesTheRows() async {
        let recorder = Recorder()
        let (model, link) = await connected(recorder)
        link.send(.daemonStopping(DaemonStopping(restart: true)))
        link.drop()
        // The watcher has handled `.reconnecting` (not just the store being there) before the negatives are checked.
        #expect(await HostScopeFixtures.eventually {
            model.handledConnections.contains { if case .reconnecting = $0 { true } else { false } }
        })
        #expect(!model.isConnected)
        #expect(model.mismatchText == nil)
        #expect(recorder.terminated == 0)
        #expect(!model.isQuitting)
        await model.store.stop()
    }

    @Test func anOrphanedHelperQuitsOnDisconnect() async {
        let recorder = Recorder()
        let (model, link) = await connected(recorder)
        recorder.parent = 1
        link.drop()
        #expect(await HostScopeFixtures.eventually { recorder.terminated == 1 })
        #expect(model.isQuitting)
    }

    @Test func anOrphanedHelperQuitsOnItsPeriodicCheck() async {
        let recorder = Recorder()
        let sleep = ManualSleep()
        let (model, _) = await connected(recorder, sleep: sleep)
        _ = await HostScopeFixtures.eventually { sleep.pending(MenuBarHelperModel.orphanCheckInterval) == 1 }
        sleep.release(MenuBarHelperModel.orphanCheckInterval)
        // Still the daemon's child: the check runs again.
        #expect(await HostScopeFixtures.eventually { sleep.pending(MenuBarHelperModel.orphanCheckInterval) == 1 })
        #expect(recorder.terminated == 0)
        recorder.parent = 1
        sleep.release(MenuBarHelperModel.orphanCheckInterval)
        #expect(await HostScopeFixtures.eventually { recorder.terminated == 1 })
        #expect(model.isQuitting)
    }

    @Test func aDaemonThatNeverAnswersAtLaunchEndsTheHelper() async {
        let recorder = Recorder()
        let sleep = ManualSleep()
        let model = model(HostScopeFixtures.NeverConnects(), recorder: recorder, sleep: sleep)
        model.start()
        #expect(await HostScopeFixtures.eventually { sleep.pending(MenuBarHelperModel.startupTimeout) == 1 })
        #expect(recorder.terminated == 0)
        sleep.release(MenuBarHelperModel.startupTimeout)
        #expect(await HostScopeFixtures.eventually { recorder.terminated == 1 })
        #expect(model.isQuitting)
    }

    @Test func aDaemonThatAnsweredInTimeKeepsTheHelper() async {
        let recorder = Recorder()
        let sleep = ManualSleep()
        let (model, _) = await connected(recorder, sleep: sleep)
        #expect(await HostScopeFixtures.eventually { sleep.pending(MenuBarHelperModel.startupTimeout) == 1 })
        sleep.release(MenuBarHelperModel.startupTimeout)
        // The check has run its guard once its task is done.
        await model.startupCheck?.value
        #expect(recorder.terminated == 0)
        #expect(!model.isQuitting)
        await model.store.stop()
    }

    /// A daemon of another version on the socket (an older one still there during a replace, #1165): the helper shows
    /// the mismatch, never quits, and keeps retrying; once its own daemon answers it connects and the mismatch clears.
    @Test func aVersionMismatchKeepsTheHelperRetryingUntilTheDaemonMatches() async {
        let recorder = Recorder()
        let details = VersionMismatch(daemonVersion: "0.0.9", protocolVersion: ProtocolVersion.current - 1)
        let connector = MismatchThenConnects(details: details, mismatches: 3, link: ShutdownLink(daemonVersion: "2.0.0"))
        let model = MenuBarHelperModel(
            store: DaemonStore(connector: connector, backoff: Backoff(initial: .milliseconds(10), maximum: .milliseconds(10))),
            effects: MenuBarHelperModel.Effects(
                confirm: { _ in .whenIdle }, showFailure: { _ in }, terminate: { recorder.terminated += 1 },
                parentPID: { 501 }, sleep: ManualSleep().sleeper, logMismatch: { recorder.logged.append($0) })
        )
        model.start()
        #expect(await HostScopeFixtures.eventually { model.mismatchText != nil })
        #expect(model.mismatchText == "protocol differs")
        #expect(!model.isConnected)
        #expect(await HostScopeFixtures.eventually { model.isConnected })
        #expect(connector.attempts == 4)
        #expect(model.mismatchText == nil)
        // Logged (error level in the app) once for the streak, not per refused hello.
        #expect(recorder.logged == ["protocol differs"])
        #expect(recorder.failures.isEmpty)
        #expect(model.statusLine == .connected(version: "2.0.0", protocolVersion: ProtocolVersion.current))
        #expect(recorder.terminated == 0)
        #expect(!model.isQuitting)
        await model.store.stop()
    }

    /// A daemon that answered with a mismatch did answer: the startup check leaves the helper retrying (else it would
    /// quit and be relaunched every few seconds while the old daemon holds the socket).
    @Test func aMismatchedDaemonPastTheStartupTimeoutKeepsTheHelper() async {
        let recorder = Recorder()
        let sleep = ManualSleep()
        let details = VersionMismatch(daemonVersion: "0.0.9", protocolVersion: ProtocolVersion.current - 1)
        let model = model(AppModelTests.MismatchConnector(details: details), recorder: recorder, sleep: sleep)
        model.start()
        #expect(await HostScopeFixtures.eventually { model.mismatchText != nil })
        #expect(await HostScopeFixtures.eventually { sleep.pending(MenuBarHelperModel.startupTimeout) == 1 })
        sleep.release(MenuBarHelperModel.startupTimeout)
        await model.startupCheck?.value
        #expect(recorder.terminated == 0)
        #expect(!model.isQuitting)
        await model.store.stop()
    }

    /// The old daemon refused once, then nothing answers (the new one never takes the socket): the mismatch is over,
    /// so it leaves the status, a later streak is logged anew, and the startup check still quits a helper whose
    /// daemon never answered.
    @Test func aMismatchFollowedBySilenceStillHitsTheStartupTimeout() async {
        let recorder = Recorder()
        let sleep = ManualSleep()
        let details = VersionMismatch(daemonVersion: "0.0.9", protocolVersion: ProtocolVersion.current - 1)
        let connector = MismatchThenConnects(details: details, mismatches: 1, link: nil)
        let model = MenuBarHelperModel(
            store: DaemonStore(connector: connector, backoff: Backoff(initial: .milliseconds(10), maximum: .milliseconds(10))),
            effects: MenuBarHelperModel.Effects(
                confirm: { _ in .whenIdle }, showFailure: { _ in }, terminate: { recorder.terminated += 1 },
                parentPID: { 501 }, sleep: sleep.sleeper, logMismatch: { recorder.logged.append($0) })
        )
        model.start()
        #expect(await HostScopeFixtures.eventually { connector.attempts >= 2 && !model.isConnected && model.store.connection != .versionMismatch })
        #expect(await HostScopeFixtures.eventually { model.mismatchText == nil })
        #expect(recorder.logged == ["protocol differs"])
        #expect(await HostScopeFixtures.eventually { sleep.pending(MenuBarHelperModel.startupTimeout) == 1 })
        sleep.release(MenuBarHelperModel.startupTimeout)
        #expect(await HostScopeFixtures.eventually { recorder.terminated == 1 })
    }

    /// The daemon publishes the quit notice before it writes the answer. Handled first, it quits the helper, whose stop
    /// closes the link under the request: the request fails, yet the quit happened, so no alert.
    @Test func aQuitWhoseNoticeArrivesBeforeTheAnswerShowsNoFailure() async {
        let recorder = Recorder()
        let (model, link) = await connected(recorder)
        link.noticeBeforeAnswer = true
        await model.quitDaemon()
        #expect(link.shutdowns.count == 1)
        #expect(await HostScopeFixtures.eventually { recorder.terminated == 1 })
        #expect(recorder.failures.isEmpty)
    }

    @Test func theQueueLineCountsRunningAndWaitingJobsAndIsOmittedWhenIdle() {
        func job(_ seq: Int, _ state: SlotJobState) -> SlotJob {
            SlotJob(id: "xcode:\(seq)", pool: "xcode", weight: 1, state: state, project: "p", worktree: "/w", label: "build",
                    command: "xcodebuild", enqueuedAt: Date(timeIntervalSince1970: 0))
        }
        let jobs = [job(1, .running), job(2, .running), job(3, .waiting), job(4, .waiting), job(5, .waiting)]
        #expect(MenuBarHelperModel.queueLine(for: SlotSnapshot(revision: 1, pools: [], jobs: jobs)) == "2 running · 3 waiting")
        #expect(MenuBarHelperModel.queueLine(for: .empty) == nil)
        let model = model(ShutdownConnector(link: ShutdownLink()), recorder: Recorder(), sleep: ManualSleep())
        #expect(model.queueLine == nil)
    }

    private func slotJob(session: SessionID?) -> SlotJob {
        SlotJob(id: "xcode:2", pool: "xcode", weight: 1, state: .waiting, position: 1, project: "p", worktree: "/w",
                sessionID: session, label: "build", command: "xcodebuild", enqueuedAt: Date(timeIntervalSince1970: 0))
    }

    private func model(slots source: FakeSlotSource, recorder: Recorder) -> MenuBarHelperModel {
        MenuBarHelperModel(
            store: DaemonStore(connector: ShutdownConnector(link: ShutdownLink())),
            effects: MenuBarHelperModel.Effects(
                confirm: { _ in .whenIdle }, showFailure: { recorder.failures.append($0) }, terminate: {},
                parentPID: { 501 }, sleep: ManualSleep().sleeper
            ),
            slots: SlotQueue(source: { source })
        )
    }

    @Test func runNextPrioritizesTheJobsSessionAndShowsARefusal() async {
        let source = FakeSlotSource()
        let recorder = Recorder()
        let model = model(slots: source, recorder: recorder)
        let session = SessionID(host: HostID(rawValue: "mac"), local: "s")
        await model.runNext(slotJob(session: session))
        #expect(source.prioritized == [session])
        #expect(recorder.failures.isEmpty)

        source.fail(with: ProtocolError(code: .notFound, message: "That session is gone."))
        await model.runNext(slotJob(session: session))
        #expect(recorder.failures.count == 1)
    }

    @Test func runNextOfAJobWithoutASessionSendsNothing() async {
        let source = FakeSlotSource()
        let recorder = Recorder()
        await model(slots: source, recorder: recorder).runNext(slotJob(session: nil))
        #expect(source.prioritized.isEmpty)
        #expect(recorder.failures.isEmpty)
    }

    @Test func theQueueLineCountsBootedSimulatorsAlsoWithoutJobs() {
        let snapshot = SlotSnapshot(
            revision: 1, pools: [], jobs: [], simulators: [BootedSimulator(udid: "u", name: "iPhone", outside: false, reason: .idle)])
        #expect(MenuBarHelperModel.queueLine(for: snapshot) == "Idle · 1 sim")
    }

    @Test func shutDownAsksOnlyForOneInUseAndKeepPinsAndRefusalsShow() async {
        let source = FakeSlotSource()
        let recorder = Recorder()
        var asked: [String] = [], failures: [String] = []
        recorder.shutDownAnswer = false
        let model = MenuBarHelperModel(
            store: DaemonStore(connector: ShutdownConnector(link: ShutdownLink())),
            effects: MenuBarHelperModel.Effects(
                confirm: { _ in .cancel }, showFailure: { _ in }, terminate: {}, parentPID: { 501 }, sleep: ManualSleep().sleeper,
                confirmShutDown: { asked.append($0.title); return recorder.shutDownAnswer }, showSimulatorFailure: { failures.append($0) }),
            slots: SlotQueue(source: { source }))
        let idle = BootedSimulator(udid: "idle", name: "iPhone", outside: false, reason: .idle)
        let live = BootedSimulator(udid: "live", name: "iPad", outside: false, reason: .live)
        await model.shutDown(idle, usedBy: nil)
        await model.shutDown(live, usedBy: "main")
        #expect(source.shutDown == ["idle"])
        #expect(asked == ["iPad is in use by main. Shut it down anyway?"])
        recorder.shutDownAnswer = true
        await model.shutDown(live, usedBy: "main")
        #expect(source.shutDown == ["idle", "live"])
        await model.keep(idle)
        #expect(source.kept == ["idle 30"])
        source.fail(with: ProtocolError(code: .notFound, message: "gone"))
        await model.shutDown(idle, usedBy: nil)
        await model.keep(idle)
        #expect(failures.count == 2)
    }

    @Test func showInSessionOpensNothingWhenTheTabCannotBeOpened() async {
        var failures: [String] = [], opened = 0
        let model = MenuBarHelperModel(
            store: DaemonStore(connector: ShutdownConnector(link: ShutdownLink())),
            effects: MenuBarHelperModel.Effects(
                confirm: { _ in .cancel }, showFailure: { _ in }, terminate: {}, parentPID: { 501 }, sleep: ManualSleep().sleeper,
                showSimulatorFailure: { failures.append($0) }),
            slots: SlotQueue(source: { FakeSlotSource() }))
        let outside = BootedSimulator(udid: "u", name: "iPhone", outside: true, reason: .outside)
        await model.showInSession(outside) { _, _ in opened += 1 }
        #expect(opened == 0 && failures.isEmpty)
        let owned = BootedSimulator(
            udid: "u", name: "iPhone", sessionID: SessionID(host: HostID(rawValue: "mac"), local: "s"), outside: false, reason: .idle)
        await model.showInSession(owned) { _, _ in opened += 1 }
        #expect(opened == 0 && failures.count == 1)
    }

    @Test func theMismatchTextFallsBackWhenTheStoreHasNone() {
        #expect(MenuBarHelperModel.mismatchText(for: MismatchInfo(message: "protocol differs", details: nil)) == "protocol differs")
        #expect(MenuBarHelperModel.mismatchText(for: nil) == "The daemon runs a different version of Percolator.")
    }

    struct Blocked: PermanentConnectError {}

    @Test func aBlockedOrphanQuitsButAnAdoptedHelperStays() async {
        let adopted = Recorder()
        let adoptedModel = model(BlockedConnector(), recorder: adopted, sleep: ManualSleep())
        adoptedModel.start()
        #expect(await HostScopeFixtures.eventually {
            adoptedModel.handledConnections.contains { if case .blocked = $0 { true } else { false } }
        })
        #expect(!adoptedModel.isQuitting)
        #expect(adopted.terminated == 0)
        await adoptedModel.store.stop()

        let orphan = Recorder()
        orphan.parent = 1
        let orphanModel = model(BlockedConnector(), recorder: orphan, sleep: ManualSleep())
        orphanModel.start()
        #expect(await HostScopeFixtures.eventually { orphan.terminated == 1 })
        #expect(orphanModel.isQuitting)
    }

    struct BlockedConnector: DaemonConnecting {
        func connect() async throws -> any DaemonLink { throw Blocked() }
    }

    @Test func startRunsOnce() async {
        let recorder = Recorder()
        let sleep = ManualSleep()
        let model = model(HostScopeFixtures.NeverConnects(), recorder: recorder, sleep: sleep)
        model.start()
        model.start()
        #expect(await HostScopeFixtures.eventually { sleep.pending(MenuBarHelperModel.startupTimeout) == 1 })
        #expect(sleep.pending(MenuBarHelperModel.orphanCheckInterval) == 1)
        await model.store.stop()
    }
}
