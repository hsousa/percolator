import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// A job window's identity (#707): the Mac's `WindowGroup(for:)` value, so opening one already open focuses it.
/// Host-qualified: job ids repeat across Macs.
public struct SlotJobWindowID: Codable, Hashable, Sendable {
    public var host: HostRef
    public var jobID: String

    public init(host: HostRef, jobID: String) {
        self.host = host
        self.jobID = jobID
    }
}

/// What one job window holds: a lease on the host's shared `SlotTimeline` for the job (one follow per connection and
/// job) while open, and the job's nested runs from `slots.timelines`, reloaded every `childrenInterval` while the run
/// is live and once after it ended (never for a run with no timeline). Nil registry = no such host. One model per host
/// scope: the window replaces it when its host's scope changes or goes.
@MainActor @Observable
public final class SlotJobWindowModel {
    public static let childrenInterval: Duration = .seconds(10)
    public static let hostMissingMessage = String(localized: "This host is no longer in Percolator.", bundle: #bundle)

    public let id: SlotJobWindowID
    public private(set) var timeline: SlotTimeline?
    @ObservationIgnored private let registry: SlotTimelineRegistry?
    private let runs: SlotRecentRuns
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var lease: SessionLease<SlotTimeline>?
    /// The children refresh while open (tests await it).
    @ObservationIgnored public private(set) var refresh: Task<Void, Never>?

    public init(
        id: SlotJobWindowID, registry: SlotTimelineRegistry?, source: @escaping @MainActor () -> (any SlotTimelineSource)?,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.id = id
        self.registry = registry
        runs = SlotRecentRuns(source: source)
        self.clock = clock
    }

    public var isHostMissing: Bool { registry == nil }

    /// The runs nested in this one (newest first), once its meta is known.
    public var children: [SlotTimelineSummary] {
        guard let meta = timeline?.meta else { return [] }
        return SlotTimelineID.children(of: meta, in: runs.runs)
    }

    /// The window title: label, else command, else the job id (from the meta alone: cheap to observe).
    public var title: String { SlotJobDetail.title(jobID: id.jobID, meta: timeline?.meta) }

    public func detail(now: Date) -> SlotJobDetail {
        guard let timeline else {
            let phase: SlotTimeline.Phase = isHostMissing ? .unavailable(Self.hostMissingMessage) : .loading
            return SlotJobDetail(jobID: id.jobID, phase: phase, meta: nil, events: [], linesSkipped: false, exit: nil, now: now)
        }
        return SlotJobDetail(
            jobID: id.jobID, phase: timeline.phase, meta: timeline.meta, events: timeline.events, linesSkipped: timeline.linesSkipped,
            exit: timeline.exit, now: now)
    }

    /// Takes the lease and starts the children refresh. Once per open; a second call does nothing.
    public func open() {
        guard lease == nil, let registry else { return }
        let lease = SessionLease.acquire(id.jobID, from: registry)
        self.lease = lease
        timeline = lease.session
        let clock = clock, interval = Self.childrenInterval
        refresh = Task { [weak self, runs] in
            while !Task.isCancelled {
                guard let phase = self?.timeline?.phase else { return }
                if case .unavailable = phase { return }
                // Read before the load: an end seen now still gets this one load after it.
                let ended = phase == .ended
                await runs.load()
                if ended { return }
                do { try await clock.sleep(for: interval) } catch { return }
            }
        }
    }

    /// Releases the lease (the last release unfollows) and stops the refresh. The content stays for a closing window.
    public func close() {
        refresh?.cancel()
        refresh = nil
        lease?.release()
        lease = nil
    }
}
