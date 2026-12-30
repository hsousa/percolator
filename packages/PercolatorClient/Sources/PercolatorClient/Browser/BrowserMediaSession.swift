import CoreGraphics
import Foundation
import Observation
import os
import PercolatorProtocol
import Synchronization

public enum BrowserMediaPhase: Equatable, Sendable {
    case idle, attaching, streaming, reconnecting
    /// No re-attach of its own. `.tabGone` does NOT mean the tab closed (`tab.dropped` ends viewers `tabGone` while the
    /// tab stays and the next request recreates its host tab): the caller looks at the tab and calls `start()` again or
    /// leaves. `.stopped` = the daemon's browser service stopped; `.detached` = superseded by another viewer of the tab on
    /// this connection.
    case ended(BrowserMediaEndReason)
    /// The attach was refused for good (`invalidRequest`, `browserUnavailable`), or the decoder never recovered
    /// (`BrowserMediaLaneState.decoderFailed`): `start()` tries again.
    case failed(String)
    /// Two attaches in a row were answered but their lane never got a config within `startTimeout` (the daemon ignored
    /// its `start`, e.g. a stale attach superseded it): detached; `start()` tries again.
    case startTimedOut
}

/// Which session object last started for each tab key (#317): shared by a registry's sessions, so a stopped one's late
/// detach (its attach answered after `stop` gave up waiting) never ends the attach of a NEWER object for the same key
/// on the same connection (the daemon keys media by connection + tab: that detach would freeze the new picture).
@MainActor
public final class BrowserMediaSuccession {
    private var newest: [BrowserTabKey: Int] = [:]
    private var next = 0

    public init() {}

    /// A session starts for `key`: every earlier claim of it is superseded.
    func claim(_ key: BrowserTabKey) -> Int {
        next += 1
        newest[key] = next
        return next
    }

    func isNewest(_ key: BrowserTabKey, _ claim: Int) -> Bool { newest[key] == claim }
}

/// One remote view of a tab (#317): holds the tab's session topic for its whole life, attaches, opens the lane,
/// re-attaches after `stalled`/`hostUnavailable`/`unsubscribed`/connection loss with backoff, never after
/// `tabGone`/`stopped` (phase `.ended`, the caller decides).
@MainActor @Observable
public final class BrowserMediaSession {
    public static let maxQueuedInputs = 256
    /// Hard cap: button edges, keys, text and copies are taken past `maxQueuedInputs` (only motion is shed there).
    public static let hardQueuedInputs = 4 * maxQueuedInputs
    /// How long `stop` waits for attaches in flight before detaching anyway.
    public static let defaultAttachWaitLimit: Duration = .seconds(5)
    /// How long a started lane may wait for its config before it is re-attached (once), then `.startTimedOut`.
    public static let defaultStartTimeout: Duration = .seconds(5)
    static let decoderFailedMessage = "The video decoder couldn't decode this page's stream."
    private static let log = Logger(subsystem: "dev.percolator.client", category: "browser-media")

    public let key: BrowserTabKey
    public private(set) var phase: BrowserMediaPhase = .idle
    /// From the lane config (pixels).
    public private(set) var videoSize: CGSize?
    /// The current lane decoded a frame (a config alone shows nothing yet: views keep "connecting" until then).
    public private(set) var hasPicture = false

    private enum Pending {
        case input(BrowserRemoteInput)
        case copy(cut: Bool, CheckedContinuation<String?, Never>)
    }

    private enum Outcome {
        case cancelled, retry(streamed: Bool), ended(BrowserMediaEndReason), failed(String), startTimedOut
    }

    private typealias AttachResult = Result<BrowserMediaAttached, any Error>

    private struct InFlight {
        let source: any BrowserMediaSource
        let task: Task<AttachResult, Never>
    }

    @ObservationIgnored private let provider: @MainActor () -> (any BrowserMediaSource)?
    @ObservationIgnored private let sink: any SimulatorFrameSink
    @ObservationIgnored private let maxPixels: Int
    @ObservationIgnored private let maxFps: Int
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let attachWaitLimit: Duration
    @ObservationIgnored private let startTimeout: Duration
    @ObservationIgnored private let hold: TopicHold
    @ObservationIgnored private var task: Task<Void, Never>?
    /// +1 per start/stop: a run, lane or input answer of an older one changes nothing.
    @ObservationIgnored private var runID = 0
    @ObservationIgnored private var lane: BrowserMediaLane?
    @ObservationIgnored private var laneSource: (any BrowserMediaSource)?
    /// The connection the last attach went out on (answered or not): `stop` detaches there.
    @ObservationIgnored private weak var attachSentOn: (any BrowserMediaSource)?
    /// Attach requests in flight (unstructured, so the run's cancel can't cut them short): the daemon registers an
    /// attach only after preparing the tab (seconds) and runs requests concurrently, so a detach sent before the answer
    /// could overtake it (leaked daemon stream; a later attach superseded by the stale one). `stop` waits for them.
    @ObservationIgnored private var attachesInFlight: [Int: InFlight] = [:]
    @ObservationIgnored private var attachSeq = 0
    /// Attaches `stop` stopped waiting for: each detaches when it is answered (unless this session started again).
    @ObservationIgnored private var lateAttaches: [Task<Void, Never>] = []
    /// `stop`'s topic leave, deferred until its late detaches are sent (a remote refuses a detach without the topic).
    @ObservationIgnored private var lateLeave: Task<Void, Never>?
    @ObservationIgnored private let succession: BrowserMediaSuccession
    /// This object's latest `succession` claim (made by `start`).
    @ObservationIgnored private var claim = 0
    /// The lane the start watchdog ended (no config within `startTimeout`).
    @ObservationIgnored private weak var timedOutLane: BrowserMediaLane?
    @ObservationIgnored private var queue: [Pending] = []
    /// Button and key ups still queued when a lane ended (a reconnect keeps the host page, which may hold that button or
    /// key): sent first once the next lane streams. Cleared by `stop`.
    @ObservationIgnored private var closingEdges: [BrowserRemoteInput] = []
    @ObservationIgnored private var inputInFlight = false
    /// The inspector pane's size (#418) as last asked, the one the current lane's connection last got, one in flight.
    @ObservationIgnored private var wantedSize: BrowserGeometryParams?
    @ObservationIgnored private var sentSize: BrowserGeometryParams?
    @ObservationIgnored private var sizeInFlight = false

    public init(key: BrowserTabKey, topic: SessionTopic?, source: @escaping @MainActor () -> (any BrowserMediaSource)?,
                sink: any SimulatorFrameSink, maxPixels: Int, maxFps: Int = 60, backoff: Backoff = .standard,
                attachWaitLimit: Duration = BrowserMediaSession.defaultAttachWaitLimit,
                startTimeout: Duration = BrowserMediaSession.defaultStartTimeout,
                clock: any Clock<Duration> = ContinuousClock(), succession: BrowserMediaSuccession = BrowserMediaSuccession()) {
        self.key = key
        self.succession = succession
        hold = TopicHold(topic)
        provider = source
        self.sink = sink
        self.maxPixels = maxPixels
        self.maxFps = maxFps
        self.backoff = backoff
        self.attachWaitLimit = attachWaitLimit
        self.startTimeout = startTimeout
        self.clock = clock
    }

    /// Starts (or, after `.ended`/`.failed`, restarts) attaching. No-op while running.
    public func start(after previous: Task<Void, Never>? = nil) {
        guard task == nil else { return }
        runID += 1
        claim = succession.claim(key)
        let id = runID
        phase = .attaching
        task = Task {
            await previous?.value
            await self.run(id)
        }
    }

    /// Detaches once (on the connection the last attach went out on, answered or not), closes the lane, drops queued
    /// input, leaves the topic. The detach waits for attaches in flight (at most `attachWaitLimit` on the clock: a hung
    /// attach can't hold up teardown); one answered after that is detached on arrival unless this session started again
    /// (its newer attach owns the tab then; a stale attach superseding it is caught by the start watchdog). Answers
    /// landing after are otherwise ignored: no lane opens.
    public func stop() async {
        runID += 1
        let stoppedRun = runID
        let running = task
        task = nil
        running?.cancel()
        let inFlight = Array(attachesInFlight.values)
        attachesInFlight.removeAll()
        closingEdges = []
        dropInputs()
        let lane = lane
        let laneSource = laneSource
        self.lane = nil
        self.laneSource = nil
        let attachedOn = attachSentOn
        attachSentOn = nil
        phase = .idle
        videoSize = nil
        hasPicture = false
        if let lane {
            lane.end(.detached)  // ended first: the close below unroutes without a lane `stop` (the detach is the one)
            await laneSource?.closeBrowserMediaLane(lane)
        }
        let detach = BrowserMediaDetachParams(tabID: key.tab, surface: key.wireSurface)
        var late: [Task<Void, Never>] = []
        if attachedOn != nil || !inFlight.isEmpty {
            let answered = await Self.waitForAll(inFlight.map(\.task), within: attachWaitLimit, clock: clock)
            if !answered {
                Self.log.info("browser.media.attach still unanswered at stop: detaching anyway")
                for pending in inFlight { late.append(detachWhenAnswered(pending, unlessRestartedAfter: stoppedRun, claim: claim)) }
            }
        }
        if let attachedOn { try? await attachedOn.detachBrowserMedia(detach) }
        guard !late.isEmpty else {
            await hold.leave()
            return
        }
        // A remote refuses a detach without the session's topic (`notSubscribed`): the hold stays until the late
        // detaches went out, at most another `attachWaitLimit` on the clock; not left if this session started again
        // (its run holds it now).
        let clock = clock, limit = attachWaitLimit
        lateLeave = Task { [weak self] in
            _ = await Self.waitForAll(late, within: limit, clock: clock)
            guard let self, self.runID == stoppedRun else { return }
            await self.hold.leave()
        }
    }

    private func detachWhenAnswered(_ pending: InFlight, unlessRestartedAfter stoppedRun: Int, claim: Int) -> Task<Void, Never> {
        let tab = key.tab, key = key, succession = succession
        let task = Task { [weak self] in
            guard case .success = await pending.task.value else { return }
            if let self, self.runID != stoppedRun { return }
            // A newer session object for this key started (the registry made it after this one's release): its attach
            // owns the daemon's stream for this connection + tab now.
            guard succession.isNewest(key, claim) else { return }
            try? await pending.source.detachBrowserMedia(BrowserMediaDetachParams(tabID: tab, surface: key.wireSurface))
        }
        lateAttaches.append(task)
        return task
    }

    /// Test seam: waits for every late attach `stop` gave up on to be answered (and detached), then the deferred leave.
    func settleLateAttaches() async {
        while let next = lateAttaches.first {
            await next.value
            lateAttaches.removeFirst()
        }
        await lateLeave?.value
    }

    /// Test seam: the deferred topic leave only (a late attach that never answers is bounded by it).
    func settleLateLeave() async { await lateLeave?.value }

    /// `task`'s value, or nil as soon as the calling task is cancelled (`task` keeps running).
    nonisolated private static func value(of task: Task<AttachResult, Never>) async -> AttachResult? {
        let pending = Mutex<CheckedContinuation<AttachResult?, Never>?>(nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending.withLock { $0 = continuation }
                if Task.isCancelled { pending.withLock { $0.take() }?.resume(returning: nil) }
                Task {
                    let value = await task.value
                    pending.withLock { $0.take() }?.resume(returning: value)
                }
            }
        } onCancel: {
            pending.withLock { $0.take() }?.resume(returning: nil)
        }
    }

    /// Whether every task finished within `limit` on `clock`; never cancels them.
    nonisolated private static func waitForAll<T: Sendable>(_ tasks: [Task<T, Never>], within limit: Duration,
                                                            clock: any Clock<Duration>) async -> Bool {
        guard !tasks.isEmpty else { return true }
        let pending = Mutex<CheckedContinuation<Bool, Never>?>(nil)
        let timer = Mutex<Task<Void, Never>?>(nil)
        return await withCheckedContinuation { continuation in
            pending.withLock { $0 = continuation }
            timer.withLock {
                $0 = Task {
                    guard (try? await clock.sleep(for: limit)) != nil else { return }
                    pending.withLock { $0.take() }?.resume(returning: false)
                }
            }
            Task {
                for task in tasks { _ = await task.value }
                timer.withLock { $0 }?.cancel()
                pending.withLock { $0.take() }?.resume(returning: true)
            }
        }
    }

    private func run(_ id: Int) async {
        var attempt = 0
        var retriedStart = false
        while !Task.isCancelled, id == runID {
            // Remote daemons admit the media only once the session's topic is joined; held until `stop`.
            await hold.join()
            if Task.isCancelled || id != runID { return }
            switch await attachOnce(id) {
            case .cancelled: return
            case .ended(let reason):
                finishRun(id, .ended(reason))
                return
            case .failed(let message):
                finishRun(id, .failed(message))
                return
            case .startTimedOut:
                if !retriedStart {
                    // Once at once: a stale attach superseding ours is answered by a fresh one (epoch + 1).
                    retriedStart = true
                    continue
                }
                if let source = attachSentOn {
                    attachSentOn = nil
                    try? await source.detachBrowserMedia(BrowserMediaDetachParams(tabID: key.tab, surface: key.wireSurface))
                }
                finishRun(id, .startTimedOut)
                return
            case .retry(let streamed):
                if streamed {
                    attempt = 0
                    retriedStart = false
                }
            }
            if Task.isCancelled || id != runID { return }
            phase = .reconnecting
            attempt += 1
            do { try await clock.sleep(for: backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }

    private func finishRun(_ id: Int, _ final: BrowserMediaPhase) {
        guard id == runID else { return }
        phase = final
        task = nil
    }

    private func attachOnce(_ id: Int) async -> Outcome {
        guard let source = provider() else { return .retry(streamed: false) }
        let params = BrowserMediaAttachParams(tabID: key.tab, maxPixels: maxPixels, maxFps: maxFps, codecs: [.hevc444, .h264], surface: key.wireSurface,
                                              stills: true)
        attachSentOn = source
        attachSeq += 1
        let seq = attachSeq
        let request = Task { () -> AttachResult in
            do { return .success(try await source.attachBrowserMedia(params)) } catch { return .failure(error) }
        }
        attachesInFlight[seq] = InFlight(source: source, task: request)
        // Cancelled (by `stop`): the request stays in `attachesInFlight` for `stop`'s bounded wait.
        guard let result = await Self.value(of: request) else { return .cancelled }
        attachesInFlight[seq] = nil
        let attached: BrowserMediaAttached
        do {
            attached = try result.get()
        } catch {
            if Task.isCancelled || id != runID { return .cancelled }
            guard let error = error as? ProtocolError else { return .retry(streamed: false) }
            switch error.code {
            case .notSubscribed:
                await hold.rejoin()
                return .retry(streamed: false)
            case .notFound: return .ended(.tabGone)
            case .invalidRequest, .browserUnavailable: return .failed(error.message)
            default: return .retry(streamed: false)
            }
        }
        if Task.isCancelled || id != runID { return .cancelled }
        let sizeSink = SizeSink(inner: sink, onConfig: { [weak self] width, height, lane in
            guard let self, self.lane === lane else { return }
            self.videoSize = CGSize(width: Int(width), height: Int(height))
        }, onPicture: { [weak self] lane in
            guard let self, self.lane === lane else { return }
            self.hasPicture = true
        })
        let lane = await source.openBrowserMediaLane(streamID: attached.streamID, epoch: attached.epoch, sink: sizeSink)
        sizeSink.lane = lane
        if Task.isCancelled || id != runID {
            lane.end(.detached)
            await source.closeBrowserMediaLane(lane)
            return .cancelled
        }
        self.lane = lane
        laneSource = source
        await lane.start()
        let watchdog = watchStart(of: lane)
        defer { watchdog.cancel() }
        var streamed = false
        var final: BrowserMediaLaneState?
        for await state in lane.states {
            if Task.isCancelled || id != runID { return .cancelled }
            switch state {
            case .streaming:
                watchdog.cancel()
                streamed = true
                phase = .streaming
                // A new lane may be a new connection or host inspector: its size again.
                sentSize = nil
                pumpSize()
                if !closingEdges.isEmpty {
                    queue.insert(contentsOf: closingEdges.map(Pending.input), at: 0)
                    closingEdges = []
                    pumpInput()
                }
            case .ended, .connectionLost, .superseded, .decoderFailed: final = state
            case .idle, .starting: break
            }
        }
        // `stop` owns the lane once it ran.
        if Task.isCancelled || id != runID { return .cancelled }
        self.lane = nil
        laneSource = nil
        videoSize = nil
        hasPicture = false
        closingEdges += queue.compactMap(Self.closingEdge)
        dropInputs()
        await source.closeBrowserMediaLane(lane)
        if timedOutLane === lane {
            timedOutLane = nil
            return .startTimedOut
        }
        switch final {
        case .decoderFailed: return .failed(Self.decoderFailedMessage)
        case .ended(.tabGone): return .ended(.tabGone)
        case .ended(.stopped): return .ended(.stopped)
        case .ended(.detached), .superseded: return .ended(.detached)
        case .ended(.unsubscribed):
            // The connection lost the topic: join it again, then attach again.
            await hold.rejoin()
            return .retry(streamed: streamed)
        case .ended(.stalled), .ended(.hostUnavailable), .connectionLost, .idle, .starting, .streaming, nil:
            return .retry(streamed: streamed)
        }
    }

    /// Ends `lane` locally (no lane `stop`: the re-attach supersedes the daemon's stream) if it is still `.starting`
    /// `startTimeout` after its start.
    private func watchStart(of lane: BrowserMediaLane) -> Task<Void, Never> {
        let clock = clock
        let limit = startTimeout
        return Task { [weak self] in
            guard (try? await clock.sleep(for: limit)) != nil else { return }
            guard let self, self.lane === lane, lane.currentState == .starting else { return }
            Self.log.info("browser media lane got no config in time: attaching again")
            self.timedOutLane = lane
            lane.end(.detached)
        }
    }

    // MARK: Input

    /// Input in order, one in flight (`browser.input` with `remote`); moves/wheels coalesce like BrowserTabModel; dropped
    /// while not streaming.
    public func send(_ input: BrowserRemoteInput) {
        guard phase == .streaming, laneSource != nil else { return }
        switch input {
        case .copy, .cut: return  // answered: `copySelection`
        default: break
        }
        enqueue(input)
        pumpInput()
    }

    /// copy/cut: the selection text (nil when not streaming or refused). Ordered after the input queued before it.
    public func copySelection(cut: Bool) async -> String? {
        guard phase == .streaming, laneSource != nil else { return nil }
        return await withCheckedContinuation { continuation in
            queue.append(.copy(cut: cut, continuation))
            pumpInput()
        }
    }

    private func enqueue(_ input: BrowserRemoteInput) {
        if Self.coalesce(input, into: &queue) { return }
        if queue.count >= Self.maxQueuedInputs {
            if let oldest = queue.firstIndex(where: Self.isMotion) {
                queue.remove(at: oldest)
            } else if Self.isMotion(.input(input)) {
                return
            }
        }
        if queue.count >= Self.hardQueuedInputs {
            // Never an edge: the oldest non-edge goes. With nothing but edges queued (1024 unanswered button/key
            // edges and copies: the daemon isn't answering) the new input is refused instead, edge or not; the queue
            // is dropped at the lane's end anyway.
            guard let oldest = queue.firstIndex(where: { !Self.isEdge($0) }) else {
                Self.log.error("browser media input queue full of edges: refusing the new input")
                return
            }
            Self.log.error("browser media input queue over its hard cap: dropping the oldest non-edge")
            queue.remove(at: oldest)
        }
        queue.append(.input(input))
    }

    /// A queued button/key up (what a page left holding needs).
    private static func closingEdge(_ pending: Pending) -> BrowserRemoteInput? {
        switch pending {
        case .input(let input):
            switch input {
            case .mouse(let mouse) where mouse.type == .up: input
            case .key(let key) where key.type == .up: input
            default: nil
            }
        case .copy: nil
        }
    }

    private static func isMotion(_ pending: Pending) -> Bool {
        switch pending {
        case .input(.mouse(let mouse)): mouse.type == .move
        case .input(.wheel): true
        default: false
        }
    }

    /// Never shed: a dropped `up` leaves a button stuck, a dropped copy never answers.
    private static func isEdge(_ pending: Pending) -> Bool {
        switch pending {
        case .input(.mouse(let mouse)): mouse.type != .move
        case .input(.key): true
        case .copy: true
        default: false
        }
    }

    /// Merges `input` into the last queued entry: moves (same button and modifiers) keep the newest, wheels (same
    /// modifiers) sum their deltas at the newest position. Down/up, keys and text never coalesce.
    private static func coalesce(_ input: BrowserRemoteInput, into queue: inout [Pending]) -> Bool {
        guard case .input(let last)? = queue.last else { return false }
        switch (last, input) {
        case let (.mouse(old), .mouse(new))
            where old.type == .move && new.type == .move && old.button == new.button && old.modifiers == new.modifiers:
            queue[queue.count - 1] = .input(input)
            return true
        case let (.wheel(old), .wheel(new)) where old.modifiers == new.modifiers:
            let limit = BrowserRemoteInput.maxWheel
            let merged = BrowserRemoteInput.Wheel(x: new.x, y: new.y, dx: min(max(old.dx + new.dx, -limit), limit),
                                                  dy: min(max(old.dy + new.dy, -limit), limit), modifiers: new.modifiers)
            queue[queue.count - 1] = .input(.wheel(merged))
            return true
        default:
            return false
        }
    }

    private func pumpInput() {
        guard !inputInFlight, !queue.isEmpty, let source = laneSource else { return }
        inputInFlight = true
        let next = queue.removeFirst()
        let tab = key.tab, surface = key.wireSurface
        Task { [weak self] in
            switch next {
            case .input(let input):
                do {
                    _ = try await source.sendRemoteInput(BrowserInputParams(tabID: tab, remote: input, surface: surface))
                } catch {
                    Self.log.error("browser media input refused: \(String(describing: error), privacy: .public)")
                }
            case let .copy(cut, continuation):
                do {
                    let selection = try await source.sendRemoteInput(BrowserInputParams(tabID: tab, remote: cut ? .cut : .copy, surface: surface))
                    continuation.resume(returning: selection?.text)
                } catch {
                    Self.log.error("browser media copy refused: \(String(describing: error), privacy: .public)")
                    continuation.resume(returning: nil)
                }
            }
            guard let self else { return }
            self.inputInFlight = false
            self.pumpInput()
        }
    }

    /// #418: the inspector surface's pane size (points, backing scale): the host lays the inspector out at it, sent
    /// while streaming (the topic is held), newest wins, one in flight. No-op for the page (a remote viewer never resizes
    /// it) and for an empty size.
    public func setSurfaceSize(width: Int, height: Int, scale: Double) {
        guard key.surface == .inspector, width > 0, height > 0 else { return }
        wantedSize = BrowserGeometryParams(tabID: key.tab, w: width, h: height, scale: scale, surface: .inspector)
        pumpSize()
    }

    private func pumpSize() {
        guard !sizeInFlight, phase == .streaming, let wanted = wantedSize, wanted != sentSize, let source = laneSource else { return }
        sizeInFlight = true
        let lane = lane
        Task { [weak self] in
            do {
                _ = try await source.setBrowserGeometry(wanted)
            } catch {
                Self.log.error("browser inspector size refused: \(String(describing: error), privacy: .public)")
            }
            guard let self else { return }
            self.sizeInFlight = false
            // Refused or not, not sent again on this lane (the same size would fail the same way); a newer size or lane is.
            if self.lane === lane { self.sentSize = wanted }
            self.pumpSize()
        }
    }

    private func dropInputs() {
        let dropped = queue
        queue.removeAll()
        for case .copy(_, let continuation) in dropped { continuation.resume(returning: nil) }
    }

    /// Test seams: queued (not yet sent) inputs; one sent and not answered.
    var queuedInputCount: Int { queue.count }
    var hasInputInFlight: Bool { inputInFlight }
}

extension BrowserMediaSession: FollowingSession {}

/// Reports each accepted config's size and the lane's first decoded frame to the session, then passes everything to
/// the app's sink.
private final class SizeSink: SimulatorFrameSink, Sendable {
    private let inner: any SimulatorFrameSink
    private let onConfig: @MainActor @Sendable (UInt16, UInt16, BrowserMediaLane) -> Void
    private let onPicture: @MainActor @Sendable (BrowserMediaLane) -> Void
    private let laneBox = Mutex<BrowserMediaLane?>(nil)
    private let pictured = Mutex(false)

    init(inner: any SimulatorFrameSink, onConfig: @escaping @MainActor @Sendable (UInt16, UInt16, BrowserMediaLane) -> Void,
         onPicture: @escaping @MainActor @Sendable (BrowserMediaLane) -> Void) {
        self.inner = inner
        self.onConfig = onConfig
        self.onPicture = onPicture
    }

    var lane: BrowserMediaLane? {
        get { laneBox.withLock { $0 } }
        set { laneBox.withLock { $0 = newValue } }
    }

    func configure(_ config: SimulatorLaneConfig) async {
        if let lane { await onConfig(config.pixelWidth, config.pixelHeight, lane) }
        await inner.configure(config)
    }

    func decode(_ frame: SimulatorEncodedFrame) async -> Bool {
        let ok = await inner.decode(frame)
        if ok, let lane, pictured.withLock({ first in defer { first = true }; return !first }) { await onPicture(lane) }
        return ok
    }

    func prepareStill(_ still: BrowserStill) async -> CGImage? { await inner.prepareStill(still) }
    func showStill(_ image: CGImage) async { await inner.showStill(image) }
    func hideStill() async { await inner.hideStill() }
}

public typealias BrowserMediaSessionRegistry = RefCountedSessions<BrowserTabKey, BrowserMediaSession>

extension RefCountedSessions where Key == BrowserTabKey, Session == BrowserMediaSession {
    /// One media view per tab over `store`'s current connection (#317), holding the tab's session topic for its life.
    /// No warm capacity: a tab shown nowhere detaches at once. `sink` = the app's decoder for that tab's view.
    public convenience init(store: DaemonStore, maxPixels: Int, sink: @escaping @MainActor (BrowserTabKey) -> any SimulatorFrameSink) {
        // One succession for the registry: a key's new session supersedes the old one's late detaches.
        let succession = BrowserMediaSuccession()
        self.init { key in
            BrowserMediaSession(key: key, topic: SessionTopic(store, session: key.session), source: { store.browserMediaSource },
                                sink: sink(key), maxPixels: maxPixels, succession: succession)
        }
    }
}
