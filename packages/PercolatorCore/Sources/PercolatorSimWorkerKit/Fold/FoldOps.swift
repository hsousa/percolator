import Foundation

public enum FoldOp {
    public static let maxMs = 10_000
    public static let defaultMs = 600
    /// The most a `fold` waits for the screens to swap after the last hinge event.
    public static let settleLimit: Duration = .seconds(6)
    /// The most a rotate waits for the lit screen to report its new orientation.
    public static let rotateWait: Duration = .seconds(3)
    /// Worst case of one `fold`: the foldable check's look, the eased sweep (`maxMs` + one send waiting out its limit),
    /// the settle (its limit, plus a look started just before it ends). The failure path (one look instead of the settle)
    /// is shorter. The daemon's `fold` budget must exceed it.
    public static let worstCase: Duration =
        lookLimit + .milliseconds(maxMs) + GuestHingeSender.sendLimit + settleLimit + lookLimit
    /// The most one look (CoreSimulator device lookup + display enumeration + samples) is waited for; past it the look
    /// counts as none (the blocked call finishes on its own thread; the provider's serial queue holds later looks behind it).
    public static let lookLimit: Duration = .seconds(10)
}

public enum WorkerHello {
    /// `hello`'s own worst case (hooks run serially): `xcode-select` (shared by every component), the AX helper's three
    /// SDK probes, the fold hook's one bounded look, the pointer hook's one. The daemon's `hello` budget must exceed it.
    public static let worstCase: Duration = DeveloperDirectory.timeout + SDKIdentity.queryTimeout * 3 + FoldOp.lookLimit
        + PointerOp.limit
}

public enum FoldArgs {
    public struct Invalid: Error, Equatable { public let message: String }

    /// `angle` 0...180 in plain decimal (digits and one optional `.`: no sign, exponent, hex, inf or nan); `ms` an
    /// integer 0...`FoldOp.maxMs`, default `FoldOp.defaultMs`.
    public static func parse(_ args: [String: String]) throws(Invalid) -> (angle: Double, ms: Int) {
        guard let text = args["angle"], text.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              let angle = Double(text), angle.isFinite, (0.0...180.0).contains(angle) else {
            throw Invalid(message: "invalid angle")
        }
        var ms = FoldOp.defaultMs
        if let raw = args["ms"] {
            guard let value = Int(raw), (0...FoldOp.maxMs).contains(value) else { throw Invalid(message: "invalid ms") }
            ms = value
        }
        return (angle, ms)
    }

    public static func format(_ angle: Double) -> String { String(format: "%.3f", angle) }
}

public enum FoldEasing {
    /// Smoothstep from `from` to `to` over `ms`, one step per `stepMs`; always ends exactly on `to` at `ms`. `ms` 0: one step.
    public static func steps(from: Double, to: Double, ms: Int, stepMs: Int = 33) -> [(delayMs: Int, angle: Double)] {
        guard ms > 0, from != to else { return [(ms, to)] }
        let count = max(1, Int((Double(ms) / Double(max(1, stepMs))).rounded(.up)))
        return (1...count).map { index in
            let t = Double(index) / Double(count)
            let angle = index == count ? to : from + (to - from) * t * t * (3 - 2 * t)
            return (delayMs: index == count ? ms : index * ms / count, angle: angle)
        }
    }
}

public struct FoldTiming: Sendable {
    public var poll: Duration
    /// Consecutive looks that agree before the screens count as settled.
    public var stableChecks: Int
    public var limit: Duration
    public var sleep: @Sendable (Duration) async throws -> Void
    /// Clock the settle deadline is measured on (real elapsed time, refreshes included).
    public var now: @Sendable () -> ContinuousClock.Instant

    /// Bound on one look (`FoldOp.lookLimit`).
    public var lookLimit: Duration

    public init(poll: Duration, stableChecks: Int, limit: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void,
                now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
                lookLimit: Duration = FoldOp.lookLimit) {
        self.poll = poll; self.stableChecks = stableChecks; self.limit = limit; self.sleep = sleep; self.now = now
        self.lookLimit = lookLimit
    }

    public static let standard = FoldTiming(
        poll: .milliseconds(250), stableChecks: 2, limit: FoldOp.settleLimit, sleep: { try await Task.sleep(for: $0) })
}

enum FoldBlocking {
    /// Runs blocking device calls off the cooperative pool.
    static func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: work()) }
        }
    }

    /// As `run`, but nil once `limit` passes first (the work keeps running on its thread; its value is dropped).
    static func run<Value: Sendable>(limit: Duration, _ work: @escaping @Sendable () -> Value?) async -> Value? {
        let gate = OnceGate()
        let seconds = Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
        return await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
            DispatchQueue.global().async {
                let value = work()
                if gate.claim() { continuation.resume(returning: value) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if gate.claim() { continuation.resume(returning: nil) }
            }
        }
    }
}

/// True for the first `claim()` only.
final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}

/// Looks at the device and keeps `FoldState` current. Every look enumerates the screens first (`screens()`), so the
/// brightness and orientation samples that follow read that fresh look, never a stale one.
actor FoldScreenTracker {
    private struct Look: Sendable {
        var screens: [FoldScreen]
        var lit: FoldScreen
        var orientation: DeviceOrientation?
    }

    private let provider: any FoldScreenProviding
    private let state: FoldState
    private let timing: FoldTiming
    private let poses: (any GuestPoseReading)?
    private var poseTask: Task<Void, Never>?
    private var lastPoseRead: ContinuousClock.Instant?

    /// Minimum time between two background pose reads (each spawns a `log show`, ~0.8 s).
    static let poseInterval: Duration = .seconds(3)

    init(provider: any FoldScreenProviding, state: FoldState, timing: FoldTiming, poses: (any GuestPoseReading)? = nil) {
        self.provider = provider; self.state = state; self.timing = timing; self.poses = poses
    }

    /// Reads the guest's pose and keeps the cover's in `FoldState`. Reads run one after another, so a slow earlier read
    /// can never overwrite a newer one.
    func readPose() async {
        guard let poses else { return }
        let previous = poseTask
        let state = state
        let task = Task<Void, Never> {
            await previous?.value
            let start = ContinuousClock.now
            guard let pose = await poses.latest() else { return }
            state.applyPoseRead(pose, startedAt: start)
            state.publishPoseChange()
        }
        poseTask = task
        await task.value
    }

    /// While a foldable is lit (either screen), keeps its pose fresh without ever holding a look (a read is slow):
    /// at most one per `poseInterval`, in the background.
    private func refreshPoseInBackground() {
        guard poses != nil else { return }
        let now = timing.now()
        if let lastPoseRead, now - lastPoseRead < Self.poseInterval { return }
        lastPoseRead = now
        Task { await readPose() }
    }

    /// One look: screens, the brightest one, its orientation. nil (state untouched) with fewer than two screens, no
    /// reading, or past `timing.lookLimit` (a hung CoreSimulator lookup never holds `hello` or an op unbounded).
    @discardableResult
    func refresh() async -> FoldScreen? {
        let provider = provider, previous = state.snapshot.lit
        let look: Look? = await FoldBlocking.run(limit: timing.lookLimit) {
            guard let screens = try? provider.screens(), screens.count >= 2 else { return nil }
            let readings = screens.compactMap { screen in (try? provider.brightness(of: screen)).map { (screen: screen, brightness: $0) } }
            guard let lit = LitScreen.pick(readings, previous: previous) else { return nil }
            return Look(screens: screens, lit: lit, orientation: provider.orientation(of: lit))
        }
        guard let look else { return nil }
        // A lit-screen change nobody asked for (Device Hub, another client): the hinge we hold is stale, re-seed it from
        // the lit screen (180 inner, 0 cover). Inside an own op (`fold` settling) the hinge is ours: left alone.
        // Decided against the CURRENT lit screen inside `update`, not the one captured before the look: an own op that
        // settled meanwhile already moved lit and hinge, and this older look must not reset its hinge.
        let external = !state.inOwnOp
        state.update {
            let litChanged = $0.lit != nil && $0.lit?.id != look.lit.id
            $0.screens = look.screens
            $0.lit = look.lit
            $0.orientation = look.orientation
            if $0.hinge == nil || (external && litChanged) { $0.hinge = FoldPolicy.defaultHinge(innerLit: !look.lit.isMain) }
        }
        refreshPoseInBackground()
        state.publishPoseChange()
        return look.lit
    }

    /// After a rotate: the screens report the new `uiOrientation` a moment AFTER the guest event, so looks run until the
    /// lit screen's orientation differs from what it was and `stableChecks` looks agree (or `rotateWait` has passed: a
    /// screen whose content cannot turn, e.g. the closed cover's portrait-only home screen, never changes).
    func settleOrientation(rotateWait: Duration = FoldOp.rotateWait) async {
        // The closed cover's portrait-only content never turns (waiting for its `uiOrientation` made every folded rotate
        // click take 3 s), and its pose was already set from the rotate we sent (`FoldState.coverRotated`): nothing to
        // wait for. Reading the guest log here would queue behind the background read (~0.8 s each) and be just as slow.
        if state.snapshot.lit?.isMain == true { return }
        let before = state.snapshot.orientation
        var stable = 0
        var last: DeviceOrientation?
        let deadline = timing.now() + rotateWait
        while timing.now() <= deadline {
            guard await refresh() != nil else { return }
            let current = state.snapshot.orientation
            if current != before {
                stable = current == last ? stable + 1 : 1
                last = current
                if stable >= timing.stableChecks { return }
            }
            guard (try? await timing.sleep(timing.poll)) != nil else { return }
        }
    }

    /// Looks every `poll` until the lit screen matches `expectInner` (nil = any) and `stableChecks` looks agree, or `limit`.
    func settle(expectInner: Bool?) async {
        var stable = 0
        var last: UInt32?
        let deadline = timing.now() + timing.limit
        while timing.now() <= deadline {
            guard let lit = await refresh() else { return }
            let matches = expectInner.map { $0 == !lit.isMain } ?? true
            stable = matches ? (lit.id == last ? stable + 1 : 1) : 0
            last = lit.id
            if stable >= timing.stableChecks { return }
            guard (try? await timing.sleep(timing.poll)) != nil else { return }
        }
    }
}

extension FoldState {
    var litIsInner: Bool? { snapshot.lit.map { !$0.isMain } }
}

enum FoldReply {
    /// `degrees` = what the picture shows (`FoldState.shown`, the same rule as `effectiveOrientation`).
    static func result(_ snapshot: FoldState.Snapshot, tracked: DeviceOrientation) -> [String: String] {
        let inner = snapshot.lit.map { !$0.isMain } ?? false
        return [
            "angle": FoldArgs.format(snapshot.hinge ?? FoldPolicy.defaultHinge(innerLit: inner)),
            "screen": inner ? "inner" : "cover",
            "degrees": String(FoldState.shown(snapshot, tracked: tracked).degrees),
        ]
    }

    static func sendFailure(_ why: String) -> String { "hinge send failed: \(why)" }
}

extension WorkerOpTable {
    /// Registers `fold {angle, ms?}` and `foldStatus {}` (both reply `{angle, screen: cover|inner, degrees}`), the `fold`
    /// capability (>= 2 framebuffer screens, seen by the hello hook's look) and a hello hook that looks at the screens
    /// (seeding `FoldState`). Args are validated before anything touches the device or the hinge.
    public func withFold(_ provider: some FoldScreenProviding, hinge: any HingeSending, timing: FoldTiming = .standard,
                         poses: (any GuestPoseReading)? = nil) -> WorkerOpTable {
        let state = fold
        let tracked = orientation
        let tracker = FoldScreenTracker(provider: provider, state: state, timing: timing, poses: poses)
        state.afterRotate = { await tracker.settleOrientation() }
        state.follower = { await tracker.refresh() }
        state.trackedSource = { tracked.value }
        state.orientationSender = { udid, orientation in try await hinge.setOrientation(udid: udid, orientation) }
        let ensureFoldable: @Sendable () async -> Bool = {
            if state.isFoldable { return true }
            return await tracker.refresh() != nil
        }
        let foldOp: @Sendable (WorkerRequest) async -> WorkerReply = { request in
            let parsed: (angle: Double, ms: Int)
            do throws(FoldArgs.Invalid) {
                parsed = try FoldArgs.parse(request.args)
            } catch {
                return .failure(request.id, error.message)
            }
            guard await ensureFoldable() else { return .failure(request.id, "fold unavailable") }
            let from = state.snapshot.hinge ?? FoldPolicy.defaultHinge(innerLit: state.litIsInner ?? true)
            let failure: String
            do {
                try await hinge.sweep(udid: request.udid, from: from, to: parsed.angle, ms: parsed.ms)
                state.update { $0.hinge = parsed.angle }
                await tracker.settle(expectInner: FoldPolicy.expectsInner(angle: parsed.angle))
                return .success(request.id, FoldReply.result(state.snapshot, tracked: tracked.value))
            } catch is CancellationError {
                failure = "cancelled"
            } catch {
                failure = FoldReply.sendFailure("\(error)")
            }
            // The sweep may have stopped mid-ease: the hinge is unknown. A fresh look re-seeds it from the lit screen
            // (180 inner, 0 cover), so the next fold never eases from a stale `from`.
            state.update { $0.hinge = nil }
            await tracker.refresh()
            return .failure(request.id, failure)
        }
        let statusOp: @Sendable (WorkerRequest) async -> WorkerReply = { request in
            guard await ensureFoldable() else { return .failure(request.id, "fold unavailable") }
            await tracker.refresh()
            return .success(request.id, FoldReply.result(state.snapshot, tracked: tracked.value))
        }
        return registering("fold") { request in await state.performingOwnOp { await foldOp(request) } }
        .registering("foldStatus") { request in await state.performingOwnOp { await statusOp(request) } }
        .probing(CapabilityProbe(name: "fold") { frameworks in
            provider.isAvailable(frameworks) && state.isFoldable
        })
        .hooking(prepare: { _ = await tracker.refresh() }, reasons: { [:] })
    }
}
