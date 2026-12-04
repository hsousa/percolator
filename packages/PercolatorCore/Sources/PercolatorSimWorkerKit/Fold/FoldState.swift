import Foundation

/// What the worker knows about a foldable's screens. One per `WorkerOpTable` (shared by the frame source, the HID
/// controller, the accessibility op and the fold ops). Everything stays inert (main-class display, tracked rotation,
/// target 0) until a look finds two screens.
public final class FoldState: @unchecked Sendable, FrameDisplayChoosing {
    public struct Snapshot: Sendable, Equatable {
        public var screens: [FoldScreen] = []
        public var lit: FoldScreen?
        /// The lit screen's own content orientation.
        public var orientation: DeviceOrientation?
        public var hinge: Double?
        /// The guest's own device orientation for the cover (`GuestPose`): the closed cover's content never turns, this does.
        public var coverPose: DeviceOrientation?
        /// The guest's own device orientation for the inner screen (`GuestPose`); nil = ambiguous (folded) or not read.
        public var innerPose: DeviceOrientation?
        public init() {}
    }

    private let lock = NSLock()
    /// Serializes publishers (look and pose-read tasks): the pose is computed, remembered and sent as one step, so
    /// events leave in the order `lastPose` changed. Held across the sink (`ReplyWriter`'s lock is a leaf), never with `lock`.
    private let publishLock = NSLock()
    private var current = Snapshot()
    private var rotateHook: (@Sendable () async -> Void)?
    private var followHook: (@Sendable () async -> Void)?
    private var orientationHook: (@Sendable (String, DeviceOrientation) async throws -> Void)?
    private var lastFollow: ContinuousClock.Instant?
    private var following = false
    /// Set while a follow runs that started with fewer than two screens known: its first pose is sent, not only seeded.
    private var announcing = false
    private var poseHoldUntil: ContinuousClock.Instant?
    private var sink: (@Sendable (WorkerPoseEvent) -> Void)?
    private var trackedHook: (@Sendable () -> DeviceOrientation)?
    private var lastPose: WorkerPoseEvent?
    private var ownOps = 0

    /// How long after our own rotate a pose read that started earlier is ignored (the guest logs the new pose within
    /// milliseconds; a read already running would still return the old one).
    public static let poseHold: Duration = .milliseconds(1500)

    /// Our own rotate turned the lit cover to `pose`: the next reply and touch use it at once, without waiting for the
    /// guest log. Reads that started before the hold ends cannot overwrite it.
    public func coverRotated(to pose: DeviceOrientation, now: ContinuousClock.Instant = .now) {
        lock.withLock {
            current.coverPose = pose
            poseHoldUntil = now + Self.poseHold
        }
    }

    /// Stores the poses a log read found; ignored when the read started inside a rotate's hold.
    func applyPoseRead(_ pose: GuestPose, startedAt start: ContinuousClock.Instant) {
        lock.withLock {
            if let poseHoldUntil, start < poseHoldUntil { return }
            current.coverPose = pose.cover
            current.innerPose = pose.inner
        }
    }

    /// Minimum time between two `followLitScreen` looks (each samples the screens' pixels).
    public static let followInterval: Duration = .milliseconds(500)

    /// Minimum time between two looks while no look has found two screens (also every single-screen device's pace: a
    /// look there only lists the displays, no pixels).
    public static let discoverInterval: Duration = .seconds(2)

    public init() {}

    public var snapshot: Snapshot { lock.withLock { current } }

    /// Observers of `litScreenID()` changes (the frame sources: a fold must wake the damage-driven ring pump at once).
    private var litObservers: [Int: @Sendable () -> Void] = [:]
    private var nextObserver = 0

    public func update(_ change: (inout Snapshot) -> Void) {
        let notify: [@Sendable () -> Void] = lock.withLock {
            let before = Self.litScreenID(current)
            change(&current)
            return Self.litScreenID(current) == before ? [] : Array(litObservers.values)
        }
        for observer in notify { observer() }
    }

    public func addLitScreenObserver(_ onChange: @escaping @Sendable () -> Void) -> Int? {
        lock.withLock {
            nextObserver += 1
            litObservers[nextObserver] = onChange
            return nextObserver
        }
    }

    public func removeLitScreenObserver(_ token: Int) {
        _ = lock.withLock { litObservers.removeValue(forKey: token) }
    }

    var observerCount: Int { lock.withLock { litObservers.count } }

    private static func litScreenID(_ snapshot: Snapshot) -> UInt32? {
        snapshot.screens.count >= 2 ? snapshot.lit?.id : nil
    }

    public var isFoldable: Bool { snapshot.screens.count >= 2 }

    /// What the picture shows: the lit screen's own orientation (it follows a rotate: the guest app adapts), the tracked
    /// device rotation until a screen has been read.
    static func shown(screen: DeviceOrientation?, tracked: DeviceOrientation) -> DeviceOrientation { screen ?? tracked }

    /// What a touch needs, from ONE snapshot: a foldable's lit-screen orientation when known (else the tracked
    /// rotation) and the digitizer target.
    public func touchContext(tracked: DeviceOrientation) -> (orientation: DeviceOrientation, target: UInt64) {
        let snapshot = snapshot
        guard snapshot.screens.count >= 2 else { return (tracked, 0) }
        return (Self.shown(snapshot, tracked: tracked), TouchTarget.value(for: snapshot.lit))
    }

    /// The closed cover shows the guest's own pose for it when known (its content never turns); every other case is
    /// `shown(screen:tracked:)`.
    static func shown(_ snapshot: Snapshot, tracked: DeviceOrientation) -> DeviceOrientation {
        if snapshot.lit?.isMain == true, let pose = snapshot.coverPose { return pose }
        // An inner screen whose own orientation cannot be read falls back to the guest's pose for it.
        if snapshot.lit?.isMain == false, snapshot.orientation == nil, let pose = snapshot.innerPose { return pose }
        return shown(screen: snapshot.orientation, tracked: tracked)
    }

    /// What a rotate turns from: the cover's real pose when known (the tracked rotation goes stale when the hinge or
    /// Device Hub move it), else the tracked rotation.
    public func rotationBase(tracked: DeviceOrientation) -> DeviceOrientation {
        let snapshot = snapshot
        guard snapshot.screens.count >= 2, snapshot.lit?.isMain == true, let pose = snapshot.coverPose else { return tracked }
        return pose
    }

    /// What the picture shows on a foldable (`shown`), else the tracked rotation.
    public func effectiveOrientation(tracked: DeviceOrientation) -> DeviceOrientation {
        touchContext(tracked: tracked).orientation
    }

    /// What `uiTree` maps with (#1255): `effectiveOrientation`, and whether that is the content's own orientation (a
    /// foldable's lit screen read its `uiOrientation`, the cover not overridden by the guest pose): then the app's frames
    /// are in it already. A guest pose or the tracked rotation turns the device, not necessarily the app.
    public func treeSpace(tracked: DeviceOrientation) -> (orientation: DeviceOrientation, contentFollows: Bool) {
        let snapshot = snapshot
        guard snapshot.screens.count >= 2 else { return (tracked, false) }
        let orientation = Self.shown(snapshot, tracked: tracked)
        let coverPose = snapshot.lit?.isMain == true && snapshot.coverPose != nil
        return (orientation, !coverPose && snapshot.orientation != nil)
    }

    public var touchTarget: UInt64 { touchContext(tracked: .portrait).target }

    /// Re-reads the lit screen's orientation after a rotate (set by `withFold`).
    public var afterRotate: (@Sendable () async -> Void)? {
        get { lock.withLock { rotateHook } }
        set { lock.withLock { rotateHook = newValue } }
    }

    /// How a foldable is rotated (set by `withFold`: the guest vendor event, not the Purple port). nil = Purple.
    public var orientationSender: (@Sendable (String, DeviceOrientation) async throws -> Void)? {
        get { lock.withLock { orientationHook } }
        set { lock.withLock { orientationHook = newValue } }
    }

    /// The look `followLitScreen` runs (set by `withFold`: the tracker's refresh).
    public var follower: (@Sendable () async -> Void)? {
        get { lock.withLock { followHook } }
        set { lock.withLock { followHook = newValue } }
    }

    /// One look at a time: on a foldable (a look found two screens) at most every `followInterval`; before that at most
    /// every `discoverInterval` (#1103: a hello answered as the device booted saw fewer screens with a framebuffer, and
    /// without another look the picture stayed on the main-class display, the Duo's unlit one). The look that first
    /// finds two screens is announced (`publishPoseChange` sends even the first pose): the daemon re-reads `fold`.
    public func followLitScreen() async { await followLitScreen(now: .now) }

    func followLitScreen(now: ContinuousClock.Instant) async {
        let hook: (@Sendable () async -> Void)? = lock.withLock {
            guard !following, let followHook else { return nil }
            let discovering = current.screens.count < 2
            if let lastFollow, now - lastFollow < (discovering ? Self.discoverInterval : Self.followInterval) { return nil }
            following = true
            announcing = discovering
            lastFollow = now
            return followHook
        }
        guard let hook else { return }
        await hook()
        lock.withLock {
            following = false
            announcing = false
        }
    }

    public func litScreenID() -> UInt32? { Self.litScreenID(snapshot) }
}

extension FoldState {
    /// Where observed pose changes go (main: `ReplyWriter.emit`). nil = changes are still tracked, nothing is sent.
    public var poseSink: (@Sendable (WorkerPoseEvent) -> Void)? {
        get { lock.withLock { sink } }
        set { lock.withLock { sink = newValue } }
    }

    /// The tracked device rotation (`withFold` sets it): what the picture shows before a screen has been read.
    public var trackedSource: (@Sendable () -> DeviceOrientation)? {
        get { lock.withLock { trackedHook } }
        set { lock.withLock { trackedHook = newValue } }
    }

    /// An own op (rotate, orientationSet, fold, foldStatus) is running: its reply carries the pose, so none is published.
    var inOwnOp: Bool { lock.withLock { ownOps > 0 } }

    /// Runs `body` as an own op: nothing is published meanwhile, and the pose it leaves is recorded silently at the end
    /// of the outermost one (the next look de-duplicates against it).
    public func performingOwnOp<Result: Sendable>(_ body: @Sendable () async -> Result) async -> Result {
        lock.withLock { ownOps += 1 }
        let result = await body()
        let tracked = trackedOrientation()
        lock.withLock {
            ownOps -= 1
            if ownOps == 0 { lastPose = Self.pose(current, tracked: tracked) }
        }
        return result
    }

    private func trackedOrientation() -> DeviceOrientation { (lock.withLock { trackedHook })?() ?? .portrait }

    /// The pose clients should show now (`FoldReply`'s rule); nil unless a look found two screens.
    static func pose(_ snapshot: Snapshot, tracked: DeviceOrientation) -> WorkerPoseEvent? {
        guard snapshot.screens.count >= 2, let lit = snapshot.lit else { return nil }
        let inner = !lit.isMain
        let hinge = snapshot.hinge ?? FoldPolicy.defaultHinge(innerLit: inner)
        return WorkerPoseEvent(degrees: shown(snapshot, tracked: tracked).degrees, screen: inner ? "inner" : "cover",
                               angle: (hinge * 1000).rounded() / 1000)
    }

    /// Sends the pose when it differs from the last one seen. The first pose seen only seeds, except inside a discovering
    /// follow (`announcing`). Called after every look and every pose read; never during an own op.
    func publishPoseChange() {
        publishLock.withLock {
            let tracked = trackedOrientation()
            let send: (sink: @Sendable (WorkerPoseEvent) -> Void, pose: WorkerPoseEvent)? = lock.withLock {
                guard ownOps == 0, let pose = Self.pose(current, tracked: tracked) else { return nil }
                let previous = lastPose
                lastPose = pose
                guard previous.map({ $0 != pose }) ?? announcing, let sink else { return nil }
                return (sink, pose)
            }
            if let send { send.sink(send.pose) }
        }
    }

    /// The pose last seen or published (what the next look de-duplicates against).
    var recordedPose: WorkerPoseEvent? { lock.withLock { lastPose } }
}
