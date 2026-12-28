import Foundation

/// Supervises the one browser host (#322): NDJSON requests out, replies (matched by `id`) and events in. Shape follows
/// `SimWorkerClient`: generation per launch, `pending[id]` continuations with per-request timeouts, one reader task.
///
/// Launch is lazy (first `createTab`/`navigate`/`send`) and shared: concurrent callers await the same launch task, which
/// returns once the host sent `ready` (within `requestTimeout`, else the host is terminated and it counts as a crash)
/// and every tracked tab was replayed (`tab.create` with its last URL and origin; a tab the host refuses with a
/// `replayRefusalCodes` code is dropped and reported as a synthesized `tab.dropped` event; any other replay failure is a
/// crash: host terminated, tabs kept, the error thrown to the waiters). A cancelled
/// caller stops waiting at once (`CancellationError`); the launch goes on for the others. `launcher.launch()` itself is not
/// cancelled or timed out here: the production launcher must bound it (Task 3), else every waiter hangs until cancelled.
///
/// Crash policy (= `SimWorkerClient`): a crash or failed launch fails pending requests `.unavailable("crashed")`, status
/// `.restarting`, the next request relaunches after `restartDelay` (measured from the crash). A second crash with less than
/// `healthyUptime` of running time since the last ready trips the fuse (`.fused`) until `recover()`. An idle/stale teardown
/// after ≥ `healthyUptime` of running refills the budget too. A launch the host refused for this daemon's code signature
/// (`.peerRefused`, #1260) is no crash: `.stopped`, nothing spent, thrown as is.
///
/// Stale (`isStale`: the host's `ready.build` ≠ `bundledBuild()`, the provider read at each decision, so a bundle updated
/// under a running daemon is seen and a relaunch of the new binary is current): a request finding no tracked tabs and nothing pending
/// replaces the host (terminate + relaunch, no crash accounting), at most once per request and never twice for the same
/// stale build (a replacement reporting the build just replaced is kept, still `isStale`). With live tabs it is only reported.
///
/// Idle: no tabs (last `destroyTab`, or a launch that ended with none) arms `idleTimeout`; then still no tabs and nothing
/// pending → host terminated, `.stopped` (pending requests re-arm it). `createTab` disarms. The timer sleeps on the injected `clock`.
///
/// `destroyTab` forgets the tab at once, waits out an in-flight launch/replay, then sends `tab.destroy` only if the current
/// host created the tab (`live`), so replay never recreates a tab being destroyed and create always precedes destroy.
///
/// Writes: one unstructured write task per request, so lines of concurrent requests are not ordered (replies match by `id`;
/// replay is sequential). `BrowserHostConnection.write` must serialize whole lines. A write still running after
/// `writeTimeout` (5 s) fails its request `.unavailable("write failed")` and terminates the host (crash path for the rest).
///
/// `stop()` is final and idempotent: pending fail `.unavailable("stopped")`, the host is terminated, event streams end,
/// every later call throws `.unavailable("stopped")`, and so does one waiting out `restartDelay`, at once (#669).
actor BrowserHostClient {
    /// Host `kMaxTabs`. How many stay loaded is `BrowserSleepPolicy.loadedTabs` (#1666).
    static let maxTabs = 16
    /// Newest events kept per `events` subscriber that is not keeping up.
    static let eventBuffer = 256

    private static let stoppedError = BrowserHostError.unavailable("stopped")
    /// SIGTERM -> SIGKILL grace. Past the host's own 5 s hard exit (`main.mm` `kShutdownLimit`): a kill inside
    /// `CefShutdown` drops the browser's pending profile writes (Preferences, History). A healthy host is gone in < 1.5 s.
    static let defaultKillAfter: Duration = .seconds(6)

    private let launcher: any BrowserHostLaunching
    /// The bundle's current build (production: `BrowserHostLocation.buildProvider`), evaluated at each staleness decision.
    private let bundledBuild: @Sendable () -> String?
    /// Read by `BrowserService.installMedia` (#317: the media's relaunch kick after a crash waits the same delay).
    let restartDelay: Duration
    private let healthyUptime: Duration
    private let idleTimeout: Duration
    private let requestTimeout: Duration
    private let killAfter: Duration
    private let writeTimeout: Duration
    /// Idle teardown timer, `restartDelay` and `healthyUptime` (tests inject a `ManualClock`); request, write and ready
    /// timeouts use real time.
    private let clock: any Clock<Duration>

    private var connection: (any BrowserHostConnection)?
    private var generation = 0
    private var reader: Task<Void, Never>?
    /// The shared launch (+ replay); its result goes to `launchWaiters` (each removable on caller cancellation).
    private var starting: Task<Void, Never>?
    private var launchWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    /// Callers waiting out `restartDelay`; `stop()` resumes them at once.
    private var restartWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var readyWaiter: CheckedContinuation<Void, any Error>?
    private var readyTimer: Task<Void, Never>?
    private var hasReady = false
    private var hostBuild: String?
    /// The stale build we last replaced: a replacement reporting it again is kept (no replace loop).
    private var replacedBuild: String?
    private var pending: [Int: CheckedContinuation<BrowserHostReply, any Error>] = [:]
    private var timeouts: [Int: Task<Void, Never>] = [:]
    /// Per-request `writeTimeout` watchdogs, removed when the write returns.
    private var writeDeadlines: [Int: Task<Void, Never>] = [:]
    private var nextID = 1
    private var restartUsed = false
    /// Time since the last crash on `clock` (nil: no relaunch wait pending).
    private var sinceCrash: (@Sendable () -> Duration)?
    /// Time on `clock` since the current host became ready (nil: none running).
    private var runningFor: (@Sendable () -> Duration)?
    private var state: BrowserHostStatus = .stopped
    private var closed = false
    private var tracked: [BrowserHostTabInfo] = []
    /// Tab ids the current host created (by `createTab` or replay); cleared by `detach`.
    private var live: Set<String> = []
    /// Tabs the current host was told a viewer shows (#344; `viewer{attached:true}` sent); cleared by `detach`.
    private var hostViewer: Set<String> = []
    /// Ids of `createTab` calls in flight: they count against `maxTabs`.
    private var reserved: Set<String> = []
    private var idleTask: Task<Void, Never>?
    private var subscribers: [UUID: AsyncStream<BrowserHostEvent>.Continuation] = [:]

    init(launcher: any BrowserHostLaunching, bundledBuild: @escaping @Sendable () -> String?, restartDelay: Duration = .seconds(1),
         healthyUptime: Duration = .seconds(60), idleTimeout: Duration = .seconds(60),
         requestTimeout: Duration = .seconds(30), killAfter: Duration = defaultKillAfter, writeTimeout: Duration = .seconds(5),
         clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
        self.launcher = launcher
        self.writeTimeout = writeTimeout
        self.bundledBuild = bundledBuild
        self.restartDelay = restartDelay
        self.healthyUptime = healthyUptime
        self.idleTimeout = idleTimeout
        self.requestTimeout = requestTimeout
        self.killAfter = killAfter
    }

    /// A fixed bundled build (tests).
    init(launcher: any BrowserHostLaunching, bundledBuild: String?, restartDelay: Duration = .seconds(1),
         healthyUptime: Duration = .seconds(60), idleTimeout: Duration = .seconds(60),
         requestTimeout: Duration = .seconds(30), killAfter: Duration = defaultKillAfter, writeTimeout: Duration = .seconds(5),
         clock: any Clock<Duration> = ContinuousClock()) {
        self.init(launcher: launcher, bundledBuild: { bundledBuild }, restartDelay: restartDelay, healthyUptime: healthyUptime,
                  idleTimeout: idleTimeout, requestTimeout: requestTimeout, killAfter: killAfter, writeTimeout: writeTimeout,
                  clock: clock)
    }

    var status: BrowserHostStatus { state }
    /// Test seam: callers parked in the `restartDelay` sleep.
    private(set) var restartWaiterCount = 0
    /// Test seam: an idle teardown timer is armed.
    var idleArmed: Bool { idleTask != nil }

    /// The last `ready.build` differs from `bundledBuild()` now (nil build or no `ready` yet = never stale).
    var isStale: Bool {
        guard hasReady, let current = bundledBuild() else { return false }
        return hostBuild != current
    }

    var tabs: [BrowserHostTabInfo] { tracked }

    /// A new subscription to every host event (incl. `ready`), newest `eventBuffer` kept; finished by `stop()`.
    var events: AsyncStream<BrowserHostEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: BrowserHostEvent.self,
                                                            bufferingPolicy: .bufferingNewest(Self.eventBuffer))
        if closed {
            continuation.finish()
            return stream
        }
        let key = UUID()
        subscribers[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(key) }
        }
        return stream
    }

    // MARK: Requests

    func createTab(id: String, url: String, width: Int, height: Int, origin: BrowserNavigationOrigin = .person) async throws {
        try await createTab(id: id, page: BrowserPageHistory(url: url, origin: origin), width: width, height: height)
    }

    /// `page`: the address, its history and origin (#1666).
    func createTab(id: String, page: BrowserPageHistory, width: Int, height: Int) async throws {
        try precheck()
        if tracked.contains(where: { $0.id == id }) || reserved.contains(id) {
            throw BrowserHostError.host(code: "tabExists", message: "Tab \(id) already exists")
        }
        guard tracked.count + reserved.count < Self.maxTabs else { throw BrowserHostError.tabLimit }
        idleTask?.cancel()
        idleTask = nil
        reserved.insert(id)
        let tab = BrowserHostTabInfo(
            id: id, url: page.url, width: width, height: height, origin: page.origin, back: page.back, forward: page.forward)
        do {
            try await ensureRunning()
            let mine = try await createOnHost(tab)
            reserved.remove(id)
            tracked.append(tab)
            if mine == generation { live.insert(id) }
        } catch {
            reserved.remove(id)
            armIdleIfEmpty()
            throw error
        }
    }

    /// The host counts a tab until its browser has closed, a moment after it answered `tab.destroy`: at the limit a create
    /// that has room by this client's count asks again.
    /// The host (`generation`) that made it.
    private func createOnHost(_ tab: BrowserHostTabInfo) async throws -> Int {
        for _ in 0..<Self.closingRetries {
            let mine = generation
            do {
                _ = try await perform(Self.tabCreate(tab))
                return mine
            } catch BrowserHostError.host(code: "tabLimit", _) {
                try await clock.sleep(for: Self.closingRetryDelay)
                try precheck()
                try await ensureRunning()
            }
        }
        throw BrowserHostError.tabLimit
    }

    static let closingRetries = 30
    static let closingRetryDelay: Duration = .milliseconds(100)

    /// Unknown id → `.unknownTab`, no I/O. The tab is forgotten whatever the host answers; with no running host it is
    /// forgotten without launching one. Forgotten at once (an in-flight replay skips it), then waits out an in-flight
    /// launch/replay and sends `tab.destroy` only when the current host created the tab (so create always precedes destroy).
    func destroyTab(id: String) async throws {
        try precheck()
        guard tracked.contains(where: { $0.id == id }) else { throw BrowserHostError.unknownTab(id) }
        tracked.removeAll { $0.id == id }
        defer { armIdleIfEmpty() }
        if let starting { await starting.value }
        guard state == .running, connection != nil, live.remove(id) != nil else { return }
        _ = try await perform(BrowserHostRequest(op: BrowserHostOp.tabDestroy, tab: id))
    }

    func navigate(tab: String, url: String, origin: BrowserNavigationOrigin) async throws {
        try precheck()
        guard tracked.contains(where: { $0.id == tab }) else { throw BrowserHostError.unknownTab(tab) }
        try await ensureRunning()
        _ = try await perform(BrowserHostRequest(op: BrowserHostOp.nav, tab: tab, args: ["url": url, "origin": origin.rawValue]))
        if let index = tracked.firstIndex(where: { $0.id == tab }) {
            tracked[index].url = url
            tracked[index].origin = origin
        }
    }

    /// Any other op (back/forward/reload/geometry/input/zoom/screencast/cdp). `ok:false` throws (`.blocked`/`.host`).
    /// Origin tracking mirrors the host: `cdp` makes the tab `.agent` at once (refused or not); back/forward/reload with
    /// an `origin` arg set it once accepted.
    func send(_ request: BrowserHostRequest) async throws -> BrowserHostReply {
        try precheck()
        if request.op == BrowserHostOp.cdp, let tab = request.tab { setOrigin(.agent, tab: tab) }
        try await ensureRunning()
        let reply = try await perform(request)
        if [BrowserHostOp.back, BrowserHostOp.forward, BrowserHostOp.reload].contains(request.op), let tab = request.tab,
           let raw = request.args["origin"], let origin = BrowserNavigationOrigin(rawValue: raw) {
            setOrigin(origin, tab: tab)
        }
        return reply
    }

    private func setOrigin(_ origin: BrowserNavigationOrigin, tab: String) {
        if let index = tracked.firstIndex(where: { $0.id == tab }) { tracked[index].origin = origin }
    }

    /// Records whether a local viewer shows `tab` (#344; replayed after a relaunch) and tells the running host that created
    /// it. Never launches a host for it. Unknown tab → `.unknownTab`. A call during a launch waits it out: the replay sends
    /// the state recorded when it reaches the tab, so this sends only what the new host wasn't told (`hostViewer`): a host
    /// already told the same state hears nothing (no double send).
    func setViewer(tab: String, attached: Bool) async throws {
        try precheck()
        guard let index = tracked.firstIndex(where: { $0.id == tab }) else { throw BrowserHostError.unknownTab(tab) }
        tracked[index].viewer = attached
        if let starting { await starting.value }
        guard state == .running, connection != nil, live.contains(tab), hostViewer.contains(tab) != attached else { return }
        if attached { hostViewer.insert(tab) } else { hostViewer.remove(tab) }
        _ = try await perform(.viewer(tab: tab, attached: attached))
    }

    /// Readies received, one per host launch: `sendToRunningHost(_:launch:)` sends only while that host is the current one.
    private(set) var launchCount = 0

    /// Sends `request` (naming a tab) only to the host of launch `launch` while it is running and created the tab; nil
    /// (nothing sent) otherwise. Never launches, never waits for a launch (#344: refusals and answers of a host's native
    /// requests mean nothing to another host, whose ids start again at 1). An inspector surface id (#416) counts as its
    /// owner tab (the host answers `unknownTab` when the surface is gone).
    func sendToRunningHost(_ request: BrowserHostRequest, launch: Int) async throws -> BrowserHostReply? {
        try precheck()
        guard launch == launchCount, state == .running, connection != nil,
              let tab = request.tab, live.contains(BrowserHostSurface.inspectorOwner(tab) ?? tab) else { return nil }
        return try await perform(request)
    }

    /// A new media connection (#317) to the host of launch `launch` while it is running; nil (nothing opened) otherwise.
    /// Never launches, never waits for a launch. The host's refusal is thrown; it is not a crash.
    func openMedia(launch: Int) async throws -> (any BrowserHostMediaConnection)? {
        try precheck()
        guard launch == launchCount, state == .running, let connection else { return nil }
        return try await connection.openMedia()
    }

    /// Runs the host (launch/relaunch + replay as any request would, after `restartDelay` when restarting), sends nothing
    /// (#317: the media's relaunch kick after a crash with started video, so the video comes back without a request).
    func ensureHost() async throws {
        try precheck()
        try await ensureRunning()
    }

    /// The host is running or a relaunch is due (`restarting`): a later `ready` may come without `recover()` (#317).
    var mayRecover: Bool { !closed && (state == .running || state == .restarting) }

    /// Clears the fuse; the next request relaunches.
    func recover() {
        guard state == .fused else { return }
        state = .stopped
        restartUsed = false
        sinceCrash = nil
    }

    func stop() async {
        guard !closed else { return }
        closed = true
        let stopping = connection
        detach()
        sinceCrash = nil
        let restartWaiting = restartWaiters.values
        restartWaiters.removeAll()
        restartWaiting.forEach { $0.resume() }
        runningFor = nil
        if state != .fused {
            state = .stopped
            restartUsed = false
        }
        failPending(Self.stoppedError)
        resolveReady(.failure(Self.stoppedError))
        for subscriber in subscribers.values { subscriber.finish() }
        subscribers.removeAll()
        if let stopping { await stopping.terminate(killAfter: killAfter) }
    }

    // MARK: Lifecycle

    private func precheck() throws {
        if closed { throw Self.stoppedError }
        if Task.isCancelled { throw CancellationError() } // never launch a host for a caller that is already gone
    }

    private func ensureRunning() async throws {
        var replacedStale = false
        while true {
            if closed { throw Self.stoppedError }
            if starting != nil {
                try await awaitLaunch()
                continue
            }
            switch state {
            case .fused:
                throw BrowserHostError.fused
            case .running:
                guard connection != nil else {
                    state = .stopped
                    continue
                }
                // Cheap checks first: `isStale` reads the bundle (one plist read + one stat).
                if !replacedStale, tracked.isEmpty, pending.isEmpty, hostBuild != replacedBuild, isStale {
                    replacedStale = true
                    replacedBuild = hostBuild
                    await retire()
                    continue
                }
                return
            case .restarting:
                if let sinceCrash, case let remaining = restartDelay - sinceCrash(), remaining > .zero {
                    restartWaiterCount += 1
                    defer { restartWaiterCount -= 1 }
                    try await sleepOutRestart(for: remaining)
                }
                // stop/recover/another request may have run during the sleep: re-evaluate.
                if state == .restarting, starting == nil, !closed { startLaunch() }
            case .stopped:
                startLaunch()
            }
        }
    }

    private func startLaunch() {
        starting = Task { await self.runLaunch() }
    }

    /// Waits for the shared launch's result; a cancelled caller stops waiting at once (the launch goes on for others).
    private func awaitLaunch() async throws {
        let key = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    launchWaiters[key] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelLaunchWaiter(key) }
        }
    }

    private func cancelLaunchWaiter(_ key: UUID) {
        launchWaiters.removeValue(forKey: key)?.resume(throwing: CancellationError())
    }

    /// Waits `remaining` on `clock`, or until `stop()` (which ends every such wait at once: the caller then sees `stopped`), or
    /// throws `CancellationError` once the caller is cancelled.
    private func sleepOutRestart(for remaining: Duration) async throws {
        let key = UUID()
        let clock = clock
        let timer = Task { [weak self] in
            guard (try? await clock.sleep(for: remaining)) != nil else { return }
            await self?.endRestartWait(key, with: .success(()))
        }
        defer { timer.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                // No suspension since the caller's `closed` check, so only a cancellation can have come first; its
                // `onCancel` then ran before this registration and found nothing to resume.
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    restartWaiters[key] = continuation
                }
            }
        } onCancel: {
            Task { await self.endRestartWait(key, with: .failure(CancellationError())) }
        }
    }

    private func endRestartWait(_ key: UUID, with result: Result<Void, any Error>) {
        restartWaiters.removeValue(forKey: key)?.resume(with: result)
    }

    private func runLaunch() async {
        let result: Result<Void, any Error>
        do {
            try await performLaunch()
            result = .success(())
        } catch {
            result = .failure(error)
        }
        starting = nil
        let waiters = launchWaiters.values
        launchWaiters.removeAll()
        for waiter in waiters { waiter.resume(with: result) }
        if case .success = result { armIdleIfEmpty() }
    }

    private func performLaunch() async throws {
        let launched: any BrowserHostConnection
        do {
            launched = try await launcher.launch()
        } catch BrowserHostError.peerRefused {
            // #1260: the host refused this daemon's code signature. Not a crash and a relaunch can't help: stays `.stopped`,
            // no relaunch budget spent, no `host.lost`; the next request tries once more (e.g. after a fixed install).
            throw BrowserHostError.peerRefused
        } catch {
            if !closed { registerCrash() }
            throw BrowserHostError.unavailable("launch failed")
        }
        if closed {
            await launched.terminate(killAfter: killAfter)
            throw Self.stoppedError
        }
        generation += 1
        let mine = generation
        connection = launched
        hasReady = false
        hostBuild = nil
        reader = Task { [weak self] in
            for await line in launched.incoming {
                await self?.receive(line, generation: mine)
            }
            await self?.connectionEnded(generation: mine)
        }
        try await waitForReady(generation: mine)
        state = .running
        sinceCrash = nil
        runningFor = clock.stopwatch()
        try await replayTabs(generation: mine)
    }

    private func waitForReady(generation mine: Int) async throws {
        if hasReady { return }
        let timeout = requestTimeout
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            readyWaiter = continuation
            readyTimer = Task { [weak self] in
                guard (try? await Task.sleep(for: timeout)) != nil else { return }
                await self?.readyTimedOut(generation: mine)
            }
        }
    }

    private func resolveReady(_ result: Result<Void, any Error>) {
        readyTimer?.cancel()
        readyTimer = nil
        guard let waiter = readyWaiter else { return }
        readyWaiter = nil
        waiter.resume(with: result)
    }

    /// No `ready` in time: the host is terminated and it counts as a crash.
    private func readyTimedOut(generation mine: Int) async {
        guard mine == generation, readyWaiter != nil else { return }
        readyTimer = nil
        let stuck = connection
        detach()
        registerCrash()
        if let stuck { await stuck.terminate(killAfter: killAfter) }
        resolveReady(.failure(BrowserHostError.unavailable("timed out")))
    }

    /// Reply codes that refuse this tab for good (the same request would fail again on any host): replay drops the tab.
    /// Anything else (`busy`, `shuttingDown`, `unknownOp`, no code, a timeout, a write failure) is a host problem.
    static let replayRefusalCodes: Set<String> = ["blocked", "invalidRequest", "tabLimit"]

    /// Recreates every tracked tab on a fresh host. A refusal (`replayRefusalCodes`, e.g. `blocked`: an agent tab on a
    /// loopback URL) drops that tab and publishes `tab.dropped{reason: code, message}`, then replay goes on; losing the host
    /// aborts it; any other failure counts as a crash (host terminated, tabs kept for the next launch) and is thrown.
    private func replayTabs(generation mine: Int) async throws {
        for tab in tracked {
            guard mine == generation else { throw closed ? Self.stoppedError : BrowserHostError.unavailable("crashed") }
            guard tracked.contains(where: { $0.id == tab.id }) else { continue }
            // A blank tab's `url` event says "about:blank", which the host's policy refuses for agent origin: replay it as
            // the empty URL (= the browser's own initial about:blank, unclassified), as it was created (measured).
            var replay = tab
            if replay.url == "about:blank" { replay.url = "" }
            do {
                _ = try await perform(Self.tabCreate(replay, restore: true))
                if mine == generation { live.insert(tab.id) }
                // The new host starts with no viewer (#344): the tab's comes right after its create (state as recorded now).
                if mine == generation, tracked.first(where: { $0.id == tab.id })?.viewer == true {
                    // Recorded only once the host took it: a failed send leaves a later `setViewer(true)` to send it.
                    if (try? await perform(.viewer(tab: tab.id, attached: true))) != nil, mine == generation {
                        hostViewer.insert(tab.id)
                    }
                }
            } catch {
                guard mine == generation else { throw closed ? Self.stoppedError : BrowserHostError.unavailable("crashed") }
                guard let refusal = Self.replayRefusal(error) else {
                    await replayFailed()
                    throw error
                }
                guard tracked.contains(where: { $0.id == tab.id }) else { continue }
                tracked.removeAll { $0.id == tab.id }
                publish(BrowserHostEvent(event: BrowserHostEventName.tabDropped, tab: tab.id,
                                         data: ["reason": refusal.code, "message": refusal.message]))
            }
        }
    }

    private static func replayRefusal(_ error: any Error) -> (code: String, message: String)? {
        switch error as? BrowserHostError {
        case .blocked(let message): ("blocked", message)
        case let .host(code, message) where replayRefusalCodes.contains(code): (code, message)
        default: nil
        }
    }

    /// A replay failure that is not a refusal: crash path (pending fail, host terminated, budget spent).
    private func replayFailed() async {
        let failed = connection
        detach()
        failPending(BrowserHostError.unavailable("crashed"))
        registerCrash()
        if let failed { await failed.terminate(killAfter: killAfter) }
    }

    private func publish(_ event: BrowserHostEvent) {
        for subscriber in subscribers.values { subscriber.yield(event) }
    }

    /// Stale replacement or idle teardown: terminate without crash accounting. A host that ran `healthyUptime` refills
    /// the relaunch budget (as a crash after that long would), so an earlier crash can't fuse a later, unrelated one.
    private func retire() async {
        let old = connection
        detach()
        if let runningFor, runningFor() >= healthyUptime { restartUsed = false }
        runningFor = nil
        state = .stopped
        failPending(Self.stoppedError)
        if let old { await old.terminate(killAfter: killAfter) }
    }

    /// Forgets the current host: later lines/end from its reader carry an old generation and are ignored.
    private func detach() {
        generation += 1
        reader?.cancel()
        reader = nil
        connection = nil
        live.removeAll()
        hostViewer.removeAll()
        for deadline in writeDeadlines.values { deadline.cancel() }
        writeDeadlines.removeAll()
        idleTask?.cancel()
        idleTask = nil
    }

    private func connectionEnded(generation mine: Int) {
        guard mine == generation, connection != nil else { return }
        detach()
        failPending(BrowserHostError.unavailable("crashed"))
        registerCrash()
        resolveReady(.failure(BrowserHostError.unavailable("crashed")))
    }

    /// A crash or failed launch: first spends the one relaunch, second (without `healthyUptime` running) trips the fuse.
    private func registerCrash() {
        if let runningFor, runningFor() >= healthyUptime { restartUsed = false }
        runningFor = nil
        if restartUsed {
            state = .fused
            sinceCrash = nil
        } else {
            restartUsed = true
            state = .restarting
            sinceCrash = clock.stopwatch()
        }
        publish(BrowserHostEvent(event: BrowserHostEventName.hostLost, data: ["status": state == .fused ? "fused" : "restarting"]))
    }

    private func armIdleIfEmpty() {
        guard tracked.isEmpty, reserved.isEmpty, connection != nil, !closed else { return }
        idleTask?.cancel()
        let mine = generation
        let timeout = idleTimeout
        let clock = clock
        idleTask = Task { [weak self] in
            guard (try? await clock.sleep(for: timeout)) != nil else { return }
            await self?.idleExpired(generation: mine)
        }
    }

    /// Requests still pending (e.g. a tab-less `send`) postpone the teardown by another `idleTimeout`.
    private func idleExpired(generation mine: Int) async {
        guard mine == generation, connection != nil, !closed else { return }
        idleTask = nil
        guard tracked.isEmpty, reserved.isEmpty else { return }
        guard pending.isEmpty else {
            armIdleIfEmpty()
            return
        }
        await retire()
    }

    // MARK: I/O

    /// `restore`: a replay after a restart, which nobody authorized: the host gives an agent tab no private host (ADR 0024).
    private static func tabCreate(_ tab: BrowserHostTabInfo, restore: Bool = false) -> BrowserHostRequest {
        var args = ["id": tab.id, "url": tab.url, "w": String(tab.width), "h": String(tab.height),
                    "origin": tab.origin.rawValue]
        if restore { args["restore"] = "true" }
        if tab.back != BrowserPageHistory.none { args["back"] = tab.back }
        if tab.forward != BrowserPageHistory.none { args["forward"] = tab.forward }
        return BrowserHostRequest(op: BrowserHostOp.tabCreate, args: args)
    }

    private func perform(_ request: BrowserHostRequest) async throws -> BrowserHostReply {
        guard let connection else { throw BrowserHostError.unavailable("crashed") }
        var request = request
        request.id = nextID
        nextID += 1
        let line = try BrowserHostCodec.encode(request)
        let id = request.id
        let timeout = requestTimeout
        let writeTimeout = writeTimeout
        let killAfter = killAfter
        let mine = generation
        let reply = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<BrowserHostReply, any Error>) in
                // Registered before the write so a reply or crash can't slip between; whoever removes the entry resumes it.
                pending[id] = continuation
                timeouts[id] = Task { [weak self] in
                    guard (try? await Task.sleep(for: timeout)) != nil else { return }
                    await self?.expire(id)
                }
                if Task.isCancelled {
                    cancelPending(id)
                    return
                }
                let writer = Task { [weak self] in
                    do {
                        try await connection.write(line)
                        await self?.writeDone(id)
                    } catch {
                        await self?.writeFailed(id)
                    }
                }
                writeDeadlines[id] = Task { [weak self] in
                    guard (try? await Task.sleep(for: writeTimeout)) != nil else { return }
                    // Settled before the cancel: the cancelled write's own failure, or the connection's end (a half-sent
                    // line shuts the socket), would otherwise come first and leave the stuck host running (#1672).
                    let stuck = await self?.writeTimedOut(id, generation: mine)
                    writer.cancel()
                    await stuck?.terminate(killAfter: killAfter)
                }
            }
        } onCancel: {
            Task { await self.cancelPending(id) }
        }
        return try Self.check(reply)
    }

    private static func check(_ reply: BrowserHostReply) throws -> BrowserHostReply {
        if reply.ok { return reply }
        let message = reply.message ?? ""
        if reply.code == "blocked" { throw BrowserHostError.blocked(message) }
        throw BrowserHostError.host(code: reply.code ?? "", message: message)
    }

    private func receive(_ line: Data, generation mine: Int) {
        guard mine == generation, let message = BrowserHostCodec.decode(line) else { return }
        switch message {
        case let .reply(reply):
            removePending(reply.id)?.resume(returning: reply)
        case let .event(event):
            if event.event == BrowserHostEventName.ready {
                hasReady = true
                launchCount += 1
                hostBuild = event.data["build"]
                resolveReady(.success(()))
            } else if event.event == BrowserHostEventName.url, let tab = event.tab, let url = event.data["url"],
                      let index = tracked.firstIndex(where: { $0.id == tab }) {
                tracked[index].url = url
            } else if event.event == BrowserHostEventName.history, let tab = event.tab, let index = tracked.firstIndex(where: { $0.id == tab }) {
                tracked[index].back = event.data["back"] ?? BrowserPageHistory.none
                tracked[index].forward = event.data["forward"] ?? BrowserPageHistory.none
            }
            publish(event)
        }
    }

    private func unsubscribe(_ key: UUID) {
        subscribers[key] = nil
    }

    private func removePending(_ id: Int) -> CheckedContinuation<BrowserHostReply, any Error>? {
        timeouts.removeValue(forKey: id)?.cancel()
        return pending.removeValue(forKey: id)
    }

    private func cancelPending(_ id: Int) {
        removePending(id)?.resume(throwing: CancellationError())
    }

    private func expire(_ id: Int) {
        removePending(id)?.resume(throwing: BrowserHostError.unavailable("timed out"))
    }

    private func writeDone(_ id: Int) {
        writeDeadlines.removeValue(forKey: id)?.cancel()
    }

    private func writeFailed(_ id: Int) {
        writeDeadlines.removeValue(forKey: id)?.cancel()
        removePending(id)?.resume(throwing: BrowserHostError.unavailable("write failed"))
    }

    /// A write stuck past `writeTimeout`: that request fails "write failed" and the host is dropped (crash path fails the
    /// rest). Returns the dropped host, for the caller to terminate; nil when the write returned or the host went first.
    private func writeTimedOut(_ id: Int, generation mine: Int) -> (any BrowserHostConnection)? {
        guard writeDeadlines.removeValue(forKey: id) != nil else { return nil }
        removePending(id)?.resume(throwing: BrowserHostError.unavailable("write failed"))
        guard mine == generation, let stuck = connection else { return nil }
        detach()
        failPending(BrowserHostError.unavailable("crashed"))
        registerCrash()
        resolveReady(.failure(BrowserHostError.unavailable("crashed")))
        return stuck
    }

    private func failPending(_ error: BrowserHostError) {
        let continuations = pending.values
        pending.removeAll()
        for task in timeouts.values { task.cancel() }
        timeouts.removeAll()
        for continuation in continuations { continuation.resume(throwing: error) }
    }
}
