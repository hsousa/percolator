import Foundation
import PercolatorProtocol

/// The daemon's video lanes (#289): one `VideoEncodeLane` per attached udid (made on its first `start`), and the video
/// stream ids `simulator.attach` hands out per connection. Each stream remembers its udid and every session that
/// attached it on the connection: a remote connection's lane message counts only while one of those sessions is in its
/// topics. Unknown streams, another connection's stream and garbage bytes are ignored (never a connection drop).
actor SimulatorLanes {
    struct Stream: Equatable, Sendable {
        let udid: String
        /// The sessions that attached the udid on this connection (two tabs of one device share the stream).
        var sessions: Set<SessionID>
    }

    static let maxStreamCounter: UInt32 = VideoStreamIDs.maxCounter

    /// Makes the lane for an attached udid with a ring; nil = no lane (unattached, no ring): `start` → `stop(.unsupported)`.
    private let makeLane: @Sendable (String) async -> VideoEncodeLane?
    private var lanes: [String: VideoEncodeLane] = [:]
    /// Bumped per udid by `detach`: a lane made across that await is discarded.
    private var generations: [String: Int] = [:]
    /// Detaches in flight per udid: no lane is made or registered meanwhile (its ring is being torn down).
    private var detaching: [String: Int] = [:]
    private var streams: [UUID: [UInt32: Stream]] = [:]
    /// Shared with browser media (#317): one id space per connection, so a data frame routes to exactly one owner.
    let ids: VideoStreamIDs

    init(makeLane: @escaping @Sendable (String) async -> VideoEncodeLane?, ids: VideoStreamIDs = VideoStreamIDs()) {
        self.makeLane = makeLane
        self.ids = ids
    }

    /// `connection`'s stream for `udid`: the same id every time (re-attach), `SimulatorWire.streamFlag` | 1…0x3FFF_FFFF.
    /// An attach under another session adds that session to the stream (same id: one lane subscription per connection).
    func allocateStreamID(connection: UUID, udid: String, sessionID: SessionID) -> UInt32 {
        var owned = streams[connection] ?? [:]
        if let id = owned.first(where: { $0.value.udid == udid })?.key {
            owned[id]?.sessions.insert(sessionID)
            streams[connection] = owned
            return id
        }
        let id = ids.allocate(connection: connection, owner: .simulator)
        owned[id] = Stream(udid: udid, sessions: [sessionID])
        streams[connection] = owned
        return id
    }

    func lane(for udid: String) -> VideoEncodeLane? { lanes[udid] }

    /// Test seam; refused (false) while a detach of `udid` is in flight.
    @discardableResult
    func register(udid: String, lane: VideoEncodeLane) -> Bool {
        guard detaching[udid] == nil else { return false }
        lanes[udid] = lane
        return true
    }

    func unregister(udid: String) { lanes[udid] = nil }

    /// Streams `connection` holds (all connections when nil); test seam.
    func streamCount(connection: UUID? = nil) -> Int {
        guard let connection else { return streams.values.reduce(0) { $0 + $1.count } }
        return streams[connection]?.count ?? 0
    }

    /// One lane data frame from `connection`. `send` writes on that connection.
    func route(connection: UUID, data: TerminalData, isRemote: Bool, topics: Set<SessionID>, send: @escaping LaneSend) async {
        guard let message = SimulatorLaneMessage(data: data), let stream = streams[connection]?[data.streamID] else { return }
        if isRemote, topics.isDisjoint(with: stream.sessions) { return }
        guard case .start = message else {
            await lanes[stream.udid]?.receive(connection: connection, message)
            return
        }
        guard detaching[stream.udid] == nil else {
            LaneDelivery.stop(.detached, streamID: data.streamID, via: send)
            return
        }
        guard let lane = await laneMakingIfNeeded(stream.udid) else {
            // Detached while the lane was being made: `detached`, else no ring (`unsupported`).
            let reason: SimulatorLaneStopReason = detaching[stream.udid] != nil ? .detached : .unsupported
            LaneDelivery.stop(reason, streamID: data.streamID, via: send)
            return
        }
        await lane.start(connection: connection, message: message, streamID: data.streamID, send: send)
    }

    private func laneMakingIfNeeded(_ udid: String) async -> VideoEncodeLane? {
        if let lane = lanes[udid] { return lane }
        let generation = generations[udid, default: 0]
        guard let made = await makeLane(udid) else { return nil }
        // Another route made one meanwhile, or the udid was detached: keep the existing one / none.
        if let existing = lanes[udid] {
            await made.detach()
            return existing
        }
        guard generations[udid, default: 0] == generation, detaching[udid] == nil else {
            await made.detach()
            return nil
        }
        lanes[udid] = made
        return made
    }

    /// `connection` left `session`'s topic (`topics` = the ones it still has): its subscriptions on that session's
    /// streams end unless another session of the stream is still in `topics` (the streams stay, so a later `sub` +
    /// `start` resumes).
    func sessionUnsubscribed(connection: UUID, session: SessionID, topics: Set<SessionID> = []) async {
        let udids = Set((streams[connection] ?? [:]).values
            .filter { $0.sessions.contains(session) && $0.sessions.isDisjoint(with: topics) }.map(\.udid))
        // Not `connectionEnded`: the start rate limit survives an unsub/sub cycle.
        for udid in udids { await lanes[udid]?.unsubscribe(connection) }
    }

    /// Test seam: the next allocation for `connection` uses `value + 1` (wrap tests).
    func setCounter(_ value: UInt32, connection: UUID) { ids.setCounter(value, connection: connection) }

    /// The ids go with the streams; the shared counter is reset by `VideoStreamIDs.connectionEnded` (the server, once
    /// both owners ran).
    func connectionEnded(_ connection: UUID) async {
        let owned = streams.removeValue(forKey: connection) ?? [:]
        for id in owned.keys { ids.release(connection: connection, id: id) }
        let udids = Set(owned.values.map(\.udid))
        for udid in udids { await lanes[udid]?.connectionEnded(connection) }
    }

    /// A session's hold on `udid` was released while the udid stays held: the session leaves `connection`'s stream (its
    /// topic no longer admits it). When the connection released its last hold (`connectionReleased`) or no session of
    /// the stream is left, the stream is forgotten (later lane messages on it are ignored; a re-attach allocates a
    /// fresh one) and the connection's subscription and held start end. The start rate limit stays (as
    /// `unsubscribe`), so a detach/attach cycle never bypasses it.
    func release(_ released: SimulatorService.ReleasedHold) async {
        let connection = released.connection, udid = released.udid
        guard var owned = streams[connection], let id = owned.first(where: { $0.value.udid == udid })?.key else {
            if released.connectionReleased { await lanes[udid]?.unsubscribe(connection) }
            return
        }
        owned[id]?.sessions.remove(released.session)
        guard released.connectionReleased || owned[id]?.sessions.isEmpty == true else {
            streams[connection] = owned
            return
        }
        owned[id] = nil
        ids.release(connection: connection, id: id)
        streams[connection] = owned.isEmpty ? nil : owned
        await lanes[udid]?.unsubscribe(connection)
    }

    /// The sessions `connection`'s stream for `udid` belongs to (test seam).
    func streamSessions(connection: UUID, udid: String) -> Set<SessionID> {
        streams[connection]?.values.first { $0.udid == udid }?.sessions ?? []
    }

    /// The udid was detached (or shut down): its lane sends `stop(.detached)`, stops its encoders and unmaps the ring.
    /// Until this returns, a `start` for `udid` is answered `stop(.detached)` and no lane is made; one being made
    /// (generation bumped on entry and exit) is discarded.
    func detach(udid: String) async {
        generations[udid, default: 0] += 1
        detaching[udid, default: 0] += 1
        defer {
            generations[udid, default: 0] += 1
            if let count = detaching[udid], count > 1 { detaching[udid] = count - 1 } else { detaching[udid] = nil }
        }
        guard let lane = lanes.removeValue(forKey: udid) else { return }
        await lane.detach()
    }
}

/// The production `RingSource`: the worker's ring as `SimulatorService` recorded it, mapped read-only. When the mapped
/// ring turns stale (the worker retired it: resize or restart stamps the successor's epoch), asks the service, which
/// re-reads the ring and unlinks the stale name (`refreshRingIfStale`), then maps the new one. The watchdog's `remap`
/// forces that re-read for a ring no one marked stale (a crashed worker's).
final class ServiceRingSource: RingSource, @unchecked Sendable {
    let udid: String
    private let service: SimulatorService
    private let lock = NSLock()
    private var ring: FrameRing
    private var mappedEpoch: UInt32
    private var closed = false

    private init(udid: String, service: SimulatorService, ring: FrameRing, epoch: UInt32) {
        self.udid = udid
        self.service = service
        self.ring = ring
        mappedEpoch = epoch
    }

    /// nil when `udid` has no recorded ring or it can't be mapped.
    static func open(udid: String, service: SimulatorService) async -> ServiceRingSource? {
        guard let info = await service.ring(udid: udid), let ring = try? FrameRing(name: info.name) else { return nil }
        return ServiceRingSource(udid: udid, service: service, ring: ring, epoch: info.epoch)
    }

    private var current: FrameRing { lock.withLock { ring } }

    func latest() -> FrameRing.Snapshot? { current.latestStable() }
    var frameCounter: UInt64 { current.header.frameCounter }
    var epoch: UInt32 { lock.withLock { mappedEpoch } }

    func refresh() async -> Bool {
        let (mapped, epoch) = lock.withLock { (ring, mappedEpoch) }
        guard mapped.isStale(against: epoch) else { return false }
        guard let info = await service.refreshRingIfStale(udid: udid, staleEpoch: epoch) else { return false }
        return adopt(info, replacing: mapped)
    }

    func workerRunning() async -> Bool { await service.workerStatus(udid: udid) == .running }

    /// The recorded ring names another ring than the mapped one → map it (no `ringStart`: only what the service holds).
    func followRecorded() async -> Bool {
        guard let info = await service.ring(udid: udid) else { return false }
        let mapped = lock.withLock { ring }
        guard info.name != mapped.name else { return false }
        return adopt(info, replacing: mapped)
    }

    /// Fused/stopped/unattached → nothing (no I/O). Running or restarting → `refreshRingIfStale` with the mapped epoch:
    /// a recorded newer ring comes back as is, else `ringStart` re-reads it (relaunching a crashed worker).
    func remap() async -> Bool {
        let status = await service.workerStatus(udid: udid)
        guard status == .running || status == .restarting else { return false }
        let (mapped, epoch) = lock.withLock { (ring, mappedEpoch) }
        guard let info = await service.refreshRingIfStale(udid: udid, staleEpoch: epoch) else { return false }
        return adopt(info, replacing: mapped)
    }

    /// Maps `info` in place of `mapped` when it names another ring; true when swapped.
    private func adopt(_ info: SimulatorService.RingInfo, replacing mapped: FrameRing) -> Bool {
        guard info.name != mapped.name, let fresh = try? FrameRing(name: info.name) else {
            // Same ring (the recorded epoch disagreed with its header): adopt the header's, so this doesn't re-ask each tick.
            if info.name == mapped.name { lock.withLock { if ring === mapped { mappedEpoch = mapped.header.epoch } } }
            return false
        }
        let swapped = lock.withLock { () -> Bool in
            guard !closed, ring === mapped else { return false }
            ring = fresh
            mappedEpoch = info.epoch
            return true
        }
        if swapped { mapped.close() } else { fresh.close() }
        return swapped
    }

    func close() {
        let mapped = lock.withLock { () -> FrameRing in
            closed = true
            return ring
        }
        mapped.close()
    }
}
