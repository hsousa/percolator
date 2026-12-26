import Foundation
import Observation
import PercolatorProtocol

/// What `SlotTimeline` and `SlotRecentRuns` need from a daemon connection (#706). `DaemonClient` is the real one.
public protocol SlotTimelineSource: AnyObject, Sendable {
    func followSlotTimeline(job: String) async throws -> (snapshot: SlotTimelineSnapshot, events: AsyncStream<SlotTimelineDelta>)
    func unfollowSlotTimeline(job: String) async throws
    func slotTimelines() async throws -> [SlotTimelineSummary]
}

extension DaemonClient: SlotTimelineSource {}

/// One xcslot job's timeline as a view model (#706, ADR 0013): follows `slots.follow` on demand, applies deltas in order,
/// re-follows after a lost connection (the new snapshot replaces everything; content stays shown meanwhile). Ended runs
/// unfollow themselves and keep their content. Share one per job (`SlotTimelineRegistry`): a connection holds one follow
/// per job, so a second model would replace the first's stream.
@MainActor @Observable
public final class SlotTimeline {
    public enum Phase: Equatable, Sendable {
        /// Following, no snapshot yet.
        case loading
        /// Following a running job.
        case live
        /// The run is over (`exit` is its status, nil when it ended without one: yielded, unqueued, writer gone).
        case ended
        /// Connection lost; the last content stays until the next snapshot.
        case reconnecting
        /// No timeline (`notFound`: an older xcslot, pruned) or a malformed id: no retrying.
        case unavailable(String)
    }

    /// Kept per list; past it the oldest go (lines also set `linesSkipped`).
    public static let maxLines = 10_000
    public static let maxEvents = 20_000
    public static let maxSamples = 20_000

    public let jobID: String
    public private(set) var phase: Phase = .loading
    public private(set) var meta: SlotTimelineMeta?
    public private(set) var events: [SlotTimelineEvent] = []
    public private(set) var samples: [SlotTimelineSample] = []
    public private(set) var lines: [String] = []
    /// Output lines are missing before or between `lines` (rotated away, cut to fit a frame, or past `maxLines`).
    public private(set) var linesSkipped = false
    /// The number of `lines[0]` since the last snapshot (lines dropped past `maxLines` count): `firstLineNumber + index`
    /// is a line's stable identity in a list (#707).
    public private(set) var firstLineNumber = 0
    public private(set) var exit: Int32?

    @ObservationIgnored private let provider: @MainActor () -> (any SlotTimelineSource)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(
        jobID: String, source: @escaping @MainActor () -> (any SlotTimelineSource)?, backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.jobID = jobID
        provider = source
        self.backoff = backoff
        self.sleep = sleep
    }

    public var ended: Bool { phase == .ended }

    /// Longest `stop()` waits for its unfollow (the daemon answers once its send loop lets go: a stalled link must not
    /// hold up teardown). Waited with the injected `sleep`.
    @ObservationIgnored var farewellLimit: Duration = .seconds(1)

    public func start(after previous: Task<Void, Never>? = nil) {
        guard task == nil else { return }
        let box = Weak(self)
        task = Task {
            await previous?.value
            await Self.run(box)
        }
    }

    /// Stops following and unfollows (bounded by `farewellLimit`), so the daemon drops its watch.
    public func stop() async {
        let running = task
        running?.cancel()
        await running?.value
        task = nil
        guard running != nil, let source = provider() else { return }
        let job = jobID, limit = farewellLimit, sleep = sleep
        let (done, finished) = AsyncStream.makeStream(of: Void.self)
        let unfollow = Task {
            try? await source.unfollowSlotTimeline(job: job)
            finished.finish()
        }
        let timer = Task {
            try? await sleep(limit)
            finished.finish()
        }
        for await _ in done {}
        timer.cancel()
        unfollow.cancel()
    }

    /// Holds the model weakly between awaits: one dropped without `stop()` ends its loop.
    private static func run(_ box: Weak) async {
        var attempt = 0
        while !Task.isCancelled {
            guard let (job, backoff, sleep, source) = box.value.map({ ($0.jobID, $0.backoff, $0.sleep, $0.provider()) }) else { return }
            if let source {
                do {
                    let (snapshot, deltas) = try await source.followSlotTimeline(job: job)
                    attempt = 0
                    // No strong binding may outlive an await: `for await` below would keep the model alive.
                    guard box.value != nil else { return }
                    box.value?.apply(snapshot)
                    if box.value?.ended == false {
                        for await delta in deltas {
                            guard let model = box.value else { return }
                            model.apply(delta)
                            if model.ended { break }
                        }
                    }
                    if box.value?.ended == true {
                        // Nothing more comes: let go of the daemon's follow now, keep the content.
                        try? await source.unfollowSlotTimeline(job: job)
                        return
                    }
                } catch is CancellationError {
                    return
                } catch let error as ProtocolError where [.notFound, .invalidRequest].contains(error.code) {
                    box.value?.phase = .unavailable(error.message)
                    return
                } catch {
                    // Back off below.
                }
            }
            if Task.isCancelled { return }
            box.value?.phase = .reconnecting
            attempt += 1
            do { try await sleep(backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }

    private func apply(_ snapshot: SlotTimelineSnapshot) {
        meta = snapshot.meta
        events = Array(snapshot.events.suffix(Self.maxEvents))
        samples = Array(snapshot.samples.suffix(Self.maxSamples))
        lines = Array(snapshot.lines.suffix(Self.maxLines))
        firstLineNumber = 0
        linesSkipped = snapshot.trimmed == true || snapshot.lines.count > Self.maxLines
        exit = snapshot.exit
        phase = snapshot.ended ? .ended : .live
    }

    private func apply(_ delta: SlotTimelineDelta) {
        if !delta.events.isEmpty { events = Self.appending(delta.events, to: events, cap: Self.maxEvents) }
        if !delta.samples.isEmpty { samples = Self.appending(delta.samples, to: samples, cap: Self.maxSamples) }
        if delta.skipped == true { linesSkipped = true }
        if !delta.lines.isEmpty {
            let total = lines.count + delta.lines.count
            if total > Self.maxLines {
                linesSkipped = true
                firstLineNumber += total - Self.maxLines
            }
            lines = Self.appending(delta.lines, to: lines, cap: Self.maxLines)
        }
        if delta.ended == true {
            exit = delta.exit
            phase = .ended
        }
    }

    private static func appending<T>(_ new: [T], to list: [T], cap: Int) -> [T] {
        let joined = list + new
        return joined.count > cap ? Array(joined.suffix(cap)) : joined
    }
}

/// Not a `weak` parameter: a parameter would keep the model alive for the whole loop.
@MainActor private struct Weak {
    weak var value: SlotTimeline?
    init(_ value: SlotTimeline) { self.value = value }
}

public typealias SlotTimelineRegistry = RefCountedSessions<String, SlotTimeline>

extension SlotTimeline: FollowingSession {}

extension RefCountedSessions where Key == String, Session == SlotTimeline {
    public convenience init(store: DaemonStore) {
        self.init { SlotTimeline(jobID: $0, source: { store.client }) }
    }
}

/// The retained runs (`slots.timelines`, newest first) for a Recent runs list (#706). `load()` replaces `runs`; an
/// answer older than the newest load is dropped. Errors keep the last list and set `failure`.
@MainActor @Observable
public final class SlotRecentRuns {
    public private(set) var runs: [SlotTimelineSummary] = []
    public private(set) var isLoading = false
    public private(set) var failure: String?

    @ObservationIgnored private let provider: @MainActor () -> (any SlotTimelineSource)?
    @ObservationIgnored private var loadID = 0

    public init(source: @escaping @MainActor () -> (any SlotTimelineSource)?) {
        provider = source
    }

    public convenience init(store: DaemonStore) {
        self.init(source: { store.client })
    }

    public func load() async {
        loadID += 1
        let id = loadID
        guard let source = provider() else {
            failure = ClientError.connectionClosed.localizedDescription
            isLoading = false // an older load still in flight must not leave it set
            return
        }
        isLoading = true
        defer { if id == loadID { isLoading = false } }
        do {
            let list = try await source.slotTimelines()
            guard id == loadID else { return }
            runs = list
            failure = nil
        } catch {
            guard id == loadID, !Task.isCancelled else { return }
            failure = (error as? ProtocolError)?.message ?? error.localizedDescription
        }
    }

    /// Loads again what changes without the queue changing (#1615): shortly after it did, and as long as a failed run is being
    /// run again (its second run may wait for a simulator, and is judged after it left the queue). Run it anew, cancelling
    /// the last one, whenever the queue's jobs change.
    public func settle(clock: any Clock<Duration> = ContinuousClock()) async {
        repeat {
            do { try await clock.sleep(for: .seconds(5)) } catch { return }
            await load()
        } while !Task.isCancelled && runs.contains { $0.rerun == .running }
    }
}
