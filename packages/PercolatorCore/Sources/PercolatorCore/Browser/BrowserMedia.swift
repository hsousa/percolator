import Foundation
import PercolatorProtocol

/// What `BrowserMedia` needs of the browser service (#317; seam, tests fake it).
protocol BrowserMediaHost: Sendable {
    /// What to encode: the page's host tab id (making the host tab if needed: BrowserService `perform` path, person
    /// origin, no takeover), or the tab's open inspector surface and its epoch (#418; none open = `invalidRequest`).
    func prepare(tab: BrowserTabID, surface: BrowserSurface) async throws -> BrowserMediaTarget
    /// A media connection to the running host, nil when none runs (never launches).
    func openMedia() async throws -> (any BrowserHostMediaConnection)?
    /// The tab still has its host tab: the host ended its encoders (`tabClosed`) for a renderer crash, not a destroy.
    func isLive(tab: BrowserTabID) async -> Bool
    /// Runs the host again after a crash (relaunch + replay, as any request would; sends nothing else).
    func relaunch() async throws
    /// A `ready` may still come without `recover()`: the host runs or a relaunch is due (not fused/stopped).
    func mayRecover() async -> Bool
    /// The host ended an inspector stream because its surface is gone (`unknownTab`) though no `inspector.closed` came:
    /// the inspector of that epoch is gone too (#418; like a surface request's `unknownTab`).
    func inspectorGone(tab: BrowserTabID, epoch: Int) async
}

/// `BrowserMediaHost.prepare`'s answer: the host id to encode, and for an inspector the epoch of the one it names.
struct BrowserMediaTarget: Equatable, Sendable {
    let hostID: String
    var inspectorEpoch: Int?
}

/// The daemon's browser video (#317): one session per (connection, tab, surface: the page or its inspector, #418), each a
/// host encoder (`sid`) whose records go to that viewer as lane data frames on a class-01 stream id (`VideoStreamIDs`,
/// shared with simulator lanes). Policy per viewer = `BrowserMediaSender`; this actor does the I/O: host controls (one
/// serial pump, so `hold` is sent as the state current at its turn), one lane send in flight per session (`LaneDelivery`,
/// stall → ended `stalled`), a 100 ms tick (pace; rate every second tick) on `clock` while any session is started.
actor BrowserMedia {
    struct Key: Hashable, Sendable {
        let connection: UUID
        let tab: BrowserTabID
        /// The page or its inspector (#418): one session each.
        let surface: BrowserSurface
    }

    /// What an attach awaiting `prepare` is for.
    private struct Target: Hashable {
        let tab: BrowserTabID
        let surface: BrowserSurface
    }

    /// A lane data frame's address: sessions by (connection, stream id), one lookup per frame.
    private struct StreamKey: Hashable {
        let connection: UUID
        let streamID: UInt32
    }

    /// A session's start (connect + encode), off the route; `token` = the session it serves.
    private struct Starting {
        let token: Int
        let task: Task<Void, Never>
    }

    /// Attaches of a tab's surface awaiting `prepare`, and how many times the tab went (`tabGone`) since the first of them.
    private struct Attaching {
        var count = 0
        var gone = 0
    }

    /// A media connect: `noHost` = none runs now (nil from `openMedia`), `refused` = the host refused it (thrown).
    private enum Connect { case connected, noHost, refused }

    private struct ConfigKey: Equatable {
        let codec: SimulatorCodec
        let width: UInt16
        let height: UInt16
        let sets: [Data]
    }

    private struct Session {
        let streamID: UInt32
        /// Attach count per (connection, tab), from 1: the lane `start` and acks must carry it.
        let epoch: UInt32
        /// Unique per registration: a superseded session's delivery result is ignored.
        let token: Int
        let session: SessionID
        let params: BrowserMediaAttachParams
        let hostTab: String
        /// The inspector's epoch (inspector sessions): only its own close ends it.
        let inspectorEpoch: Int?
        /// Whose link it is (`links`).
        var viewer: String
        var startedAt: Duration?
        var sender: BrowserMediaSender
        var tier: BrowserVideoTier
        var still = BrowserStillSender()
        /// The current host encoder; nil before `start`, while no media connection runs, and while parked.
        var sid: String?
        var send: LaneSend?
        var started = false
        /// The host ended its encoders with the tab still alive (renderer crash): restarted at the page's next `ctx`.
        var parked = false
        /// Since when the current encoder, which replaces one of the other tier, has sent nothing.
        var switchingSince: Duration?
        var inFlight = false
        var outbox: [BrowserMediaSender.Outgoing] = []
        var configKey: ConfigKey?

        var queuedBytes: Int { outbox.reduce(0) { $0 + $1.record.payload.count } }
    }

    /// How far a viewer's last video got: its next one starts there, not at the guess that takes seconds of soft pictures to
    /// climb from (#1528).
    private struct Link {
        let bitrate: Int
        let fullColour: Bool
        let at: Duration
    }

    private enum Control {
        case send(HostMediaControl)
        /// The session's hold state as it is when the pump gets here (skipped when unchanged since the last sent).
        case hold(sid: String)
    }

    static let tick: Duration = .milliseconds(100)
    static let maxSessionsPerConnection = 16
    /// For full colour's first frame (about 0.1 s).
    private static let switchDeadline: Duration = .seconds(2)
    private static let linkLasts: Duration = .seconds(60)
    /// Before that a video's bitrate is still the guess.
    private static let linkMeasured: Duration = .seconds(3)
    /// At most this at once, should the viewer have changed networks: enough for full colour.
    private static let linkBitrate = BrowserVideoTier.Limits().upBitrate
    private static let unavailable = ProtocolError(code: .browserUnavailable, message: "The browser isn't available")

    private let host: any BrowserMediaHost
    private let ids: VideoStreamIDs
    private let clock: any Clock<Duration>
    private let laneClock: LaneClock
    private let limits: BrowserMediaSender.Limits
    private let stallTimeout: Duration
    private let reconnectDelay: Duration
    private let relaunchDelay: Duration

    private var sessions: [Key: Session] = [:]
    private var streams: [StreamKey: Key] = [:]
    private var sids: [String: Key] = [:]
    private var epochs: [Key: UInt32] = [:]
    private var links: [String: Link] = [:]
    private var attaching: [Target: Attaching] = [:]
    /// The newest inspector epoch closed per tab (#418): an attach that prepared an epoch up to it registers nothing.
    private var closedInspectors: [BrowserTabID: Int] = [:]
    /// `pageReady` count per tab with sessions: a `tabClosed` parking after its `isLive` await sees a page that came back.
    private var pageGenerations: [BrowserTabID: Int] = [:]
    /// `pageGenerations` at the tab's latest `tab.crashed` (tabs with sessions): a `tabClosed` folded after the page's
    /// next `ctx` (the two arrive on different connections) sees the page already back and restarts at once.
    private var crashGenerations: [BrowserTabID: Int] = [:]
    /// After `host.lost{restarting}` with started sessions: one relaunch after `relaunchDelay` (cancelled by `ready`).
    private var relaunching: Task<Void, Never>?
    private var starting: [Key: Starting] = [:]
    /// The latest `hostRestarted`'s connect + restarts (cancelled by the next one, `hostLost`, `stop`).
    private var restarting: Task<Void, Never>?
    /// `pageReady` restarts in flight (by id), awaited by `controlsSent`.
    private var wakeups: [Int: Task<Void, Never>] = [:]
    private var nextWakeup = 0
    private var nextSid = 0
    private var nextToken = 0
    private var stopped = false

    private var media: (any BrowserHostMediaConnection)?
    private var mediaGeneration = 0
    private var connecting: Task<Connect, Never>?
    private var reader: Task<Void, Never>?
    private var reconnect: Task<Void, Never>?
    private var ticker: Task<Void, Never>?

    private var controls: [Control] = []
    private var pump: Task<Void, Never>?
    private var holdSent: [String: Bool] = [:]

    /// Media connections opened (test seam).
    private(set) var mediaConnects = 0
    /// Host records taken from the current or an earlier media connection (test seam).
    private(set) var recordsSeen = 0

    init(host: any BrowserMediaHost, ids: VideoStreamIDs, clock: any Clock<Duration> = ContinuousClock(),
         limits: BrowserMediaSender.Limits = .init(), stallTimeout: Duration = .seconds(5),
         reconnectDelay: Duration = .milliseconds(500), relaunchDelay: Duration = .seconds(1)) {
        self.host = host
        self.ids = ids
        self.clock = clock
        laneClock = LaneClock(clock)
        self.limits = limits
        self.stallTimeout = stallTimeout
        self.reconnectDelay = reconnectDelay
        self.relaunchDelay = relaunchDelay
    }

    // MARK: Seams

    func sessionCount(connection: UUID? = nil) -> Int {
        guard let connection else { return sessions.count }
        return sessions.keys.filter { $0.connection == connection }.count
    }

    func senderState(connection: UUID, tab: BrowserTabID, surface: BrowserSurface = .page) -> BrowserMediaSender? {
        sessions[Key(connection: connection, tab: tab, surface: surface)]?.sender
    }

    func sid(connection: UUID, tab: BrowserTabID, surface: BrowserSurface = .page) -> String? {
        sessions[Key(connection: connection, tab: tab, surface: surface)]?.sid
    }

    func stillPending(connection: UUID, tab: BrowserTabID, surface: BrowserSurface = .page) -> Bool {
        sessions[Key(connection: connection, tab: tab, surface: surface)]?.still.isSending ?? false
    }

    func outboxBytes(connection: UUID, tab: BrowserTabID, surface: BrowserSurface = .page) -> Int {
        sessions[Key(connection: connection, tab: tab, surface: surface)]?.queuedBytes ?? 0
    }

    func isParked(connection: UUID, tab: BrowserTabID, surface: BrowserSurface = .page) -> Bool {
        sessions[Key(connection: connection, tab: tab, surface: surface)]?.parked ?? false
    }

    /// Every pending start/restart settled and every queued host control sent (or dropped with its connection).
    func controlsSent() async {
        repeat {
            await restarting?.value
            for task in starting.values.map(\.task) + Array(wakeups.values) { await task.value }
            while let pump { await pump.value }
        } while !starting.isEmpty || !wakeups.isEmpty || pump != nil
    }

    /// The pending media reconnect (if any) ran.
    var reconnectPending: Bool { reconnect != nil }

    /// A relaunch kick is scheduled or running (test seam).
    var relaunchPending: Bool { relaunching != nil }

    /// Some connection watches the tab's page or inspector, or is about to (#1666).
    func isWatched(_ tab: BrowserTabID, surface: BrowserSurface? = nil) -> Bool {
        func watches(_ watched: BrowserTabID, _ its: BrowserSurface) -> Bool { watched == tab && (surface == nil || its == surface) }
        return sessions.keys.contains { watches($0.tab, $0.surface) } || attaching.keys.contains { watches($0.tab, $0.surface) }
    }

    // MARK: Requests

    func attach(_ params: BrowserMediaAttachParams, connection: UUID, session: SessionID) async throws -> BrowserMediaAttached {
        guard !stopped else { throw Self.unavailable }
        guard BrowserMediaAttachParams.maxPixelsRange.contains(params.maxPixels) else {
            throw ProtocolError(code: .invalidRequest, message: "Browser video maxPixels is 4096 to \(4096 * 2304)")
        }
        guard BrowserMediaAttachParams.fpsRange.contains(params.maxFps) else {
            throw ProtocolError(code: .invalidRequest, message: "Browser video maxFps is 1 to 60")
        }
        guard params.codecs.contains(.h264) else { throw ProtocolError(code: .invalidRequest, message: "Browser video needs H.264") }
        let tab = params.tabID
        let surface = params.surface ?? .page
        let key = Key(connection: connection, tab: tab, surface: surface)
        // Sanity cap per connection (each session is a host encoder; the host caps 8 per tab, 32 in all): a supersede of
        // its own stream is always fine.
        let mine = sessions.keys.filter { $0.connection == connection && $0 != key }.count
        guard mine < Self.maxSessionsPerConnection else {
            throw ProtocolError(code: .invalidRequest, message: "At most \(Self.maxSessionsPerConnection) browser videos per connection")
        }
        let target = Target(tab: tab, surface: surface)
        attaching[target, default: Attaching()].count += 1
        let before = attaching[target] ?? Attaching()
        defer { attachDone(target) }
        let prepared = try await host.prepare(tab: tab, surface: surface)
        guard !stopped else { throw Self.unavailable }
        // The tab was forgotten, or the inspector `prepare` named closed, while `prepare` ran (that end found nothing to
        // end): nothing to register. A newer inspector opened since is fine.
        guard attaching[target]?.gone == before.gone else { throw ProtocolError(code: .notFound, message: "No such browser tab \(tab)") }
        if let epoch = prepared.inspectorEpoch, let closed = closedInspectors[tab], epoch <= closed { throw BrowserService.noInspector(tab) }
        let epoch = (epochs[key] ?? 0) + 1
        epochs[key] = epoch
        nextToken += 1
        let streamID: UInt32
        if let old = sessions[key] {
            remember(old)
            // Supersede: same stream, new epoch; the old encoder stops.
            streamID = old.streamID
            starting.removeValue(forKey: key)?.task.cancel()
            if let sid = old.sid { retire(sid, stopHost: true) }
        } else {
            streamID = ids.allocate(connection: connection, owner: .browser)
            streams[StreamKey(connection: connection, streamID: streamID)] = key
        }
        sessions[key] = Session(streamID: streamID, epoch: epoch, token: nextToken, session: session, params: params, hostTab: prepared.hostID,
                                inspectorEpoch: prepared.inspectorEpoch, viewer: connection.uuidString,
                                sender: BrowserMediaSender(limits: limits),
                                tier: BrowserVideoTier(available: params.codecs.contains(.hevc444)))
        stopTickerIfIdle()
        return BrowserMediaAttached(streamID: streamID, epoch: epoch)
    }

    private func attachDone(_ target: Target) {
        guard var entry = attaching[target] else { return }
        entry.count -= 1
        attaching[target] = entry.count > 0 ? entry : nil
    }

    /// The client let the stream (of the surface it names) go: no ended envelope.
    func detach(_ params: BrowserMediaDetachParams, connection: UUID) async {
        end(Key(connection: connection, tab: params.tabID, surface: params.surface ?? .page), .detached, notify: false)
    }

    /// One lane data frame on a browser stream id. Garbage, another connection's id, and a remote connection without
    /// the session's topic: ignored. `device`: the paired device's id, the same after a reconnect.
    func route(connection: UUID, device: String? = nil, data: TerminalData, isRemote: Bool, topics: Set<SessionID>, send: @escaping LaneSend) async {
        guard let message = SimulatorLaneMessage(data: data),
              let key = streams[StreamKey(connection: connection, streamID: data.streamID)], let session = sessions[key]
        else { return }
        if isRemote, !topics.contains(session.session) { return }
        switch message {
        case let .start(_, epoch, _, _, _):
            guard epoch == session.epoch, !session.started else { return }
            sessions[key]?.started = true
            sessions[key]?.send = send
            resume(key, viewer: device ?? connection.uuidString)
            ensureTicker()
            // The server awaits `route` in the connection's read loop: the connect (up to the media connect timeout) runs
            // off it, so that connection's other frames (acks, terminal input) and other connections' starts go on.
            let token = session.token
            starting[key] = Starting(token: token, task: Task { await self.startNow(key, token: token) })
        case let .ack(epoch, seq, _):
            guard epoch == session.epoch, session.started else { return }
            let actions = sessions[key]?.sender.ack(seq: seq, now: laneClock.elapsed()) ?? []
            perform(actions, key)
            deliver(key)
        case let .stillAck(epoch, content, index):
            guard epoch == session.epoch, session.started else { return }
            sessions[key]?.still.ack(content: content, index: index, now: laneClock.elapsed())
            deliver(key)
        case .keyframeRequest:
            guard session.started else { return }
            let actions = sessions[key]?.sender.keyframeRequested(now: laneClock.elapsed()) ?? []
            perform(actions, key)
        case .stop:
            end(key, .detached, notify: false)
        case .config, .frame, .still:
            return
        }
    }

    private func startNow(_ key: Key, token: Int) async {
        let connected = await connectMedia() == .connected
        defer { if starting[key]?.token == token { starting[key] = nil } }
        // Ended or superseded meanwhile (its task cancelled): nothing to start.
        guard !Task.isCancelled, sessions[key]?.token == token else { return }
        guard connected else {
            end(key, .hostUnavailable, notify: true)
            return
        }
        // A restart already gave it an encoder, or the page crashed meanwhile.
        guard let current = sessions[key], current.sid == nil, !current.parked else { return }
        startEncoder(key)
    }

    // MARK: Lifecycle

    /// `unsub session:<id>`: that connection's streams of the session end (`unsubscribed`).
    func sessionUnsubscribed(connection: UUID, session: SessionID) async {
        for (key, value) in sessions where key.connection == connection && value.session == session {
            end(key, .unsubscribed, notify: true)
        }
    }

    /// The connection is gone: its sessions end silently, ids released.
    func connectionEnded(_ connection: UUID) async {
        for key in sessions.keys where key.connection == connection { end(key, .detached, notify: false) }
        for key in epochs.keys where key.connection == connection { epochs[key] = nil }
    }

    /// The tab was forgotten (close, archive, project removal, `tab.dropped`): its sessions end `tabGone`.
    func tabGone(_ tab: BrowserTabID) async {
        for surface in BrowserSurface.allCases { attaching[Target(tab: tab, surface: surface)]?.gone += 1 }
        for key in sessions.keys where key.tab == tab { end(key, .tabGone, notify: true) }
        for key in epochs.keys where key.tab == tab { epochs[key] = nil }
        closedInspectors[tab] = nil
        pageGenerations[tab] = nil
        crashGenerations[tab] = nil
    }

    /// The tab's inspector ended daemon-side (#418; `BrowserService.clearInspector`: closed, page crash, host lost or
    /// replaced, surface gone): its streams end `tabGone` (the tab may well stay). Never restarted: the daemon never
    /// reopens an inspector, a new one is a new attach.
    func inspectorClosed(_ tab: BrowserTabID, epoch: Int) async {
        closedInspectors[tab] = max(closedInspectors[tab] ?? epoch, epoch)
        for (key, session) in sessions where key.tab == tab && (session.inspectorEpoch ?? .max) <= epoch {
            end(key, .tabGone, notify: true)
        }
        guard !sessions.keys.contains(where: { $0.tab == tab && $0.surface == .inspector }) else { return }
        for key in epochs.keys where key.tab == tab && key.surface == .inspector { epochs[key] = nil }
    }

    /// The tab's renderer crashed (`tab.crashed` fold): its sessions' `tabClosed` may arrive before or after the page's
    /// next `ctx`; recorded so a late one restarts at once.
    func pageCrashed(_ tab: BrowserTabID) async {
        guard hasPageSessions(tab) else { return }
        crashGenerations[tab] = pageGenerations[tab, default: 0]
    }

    /// The tab's page is back (`ctx` with a context id): parked sessions (renderer crash) restart with new sids (the
    /// connect off the caller: the service's event fold).
    func pageReady(_ tab: BrowserTabID) async {
        guard hasPageSessions(tab) else { return }
        pageGenerations[tab, default: 0] += 1
        let parked = sessions.filter { $0.key.tab == tab && $0.value.parked && $0.value.started }.map(\.key)
        // The crash's `tabClosed` came first: this `ctx` answers it (a later one must not restart into the next crash).
        if !parked.isEmpty { crashGenerations[tab] = nil }
        restartParked(parked)
    }

    /// Page generations are kept only for tabs with page sessions (an inspector session is never parked).
    private func hasPageSessions(_ tab: BrowserTabID) -> Bool { sessions.keys.contains { $0.tab == tab && $0.surface == .page } }

    private func restartParked(_ keys: [Key]) {
        guard !keys.isEmpty, !stopped else { return }
        nextWakeup += 1
        let id = nextWakeup
        wakeups[id] = Task {
            if await self.connectMedia() == .connected, !Task.isCancelled {
                for key in keys where self.sessions[key]?.parked == true { self.startEncoder(key) }
            }
            self.wakeups[id] = nil
        }
    }

    /// A new host is ready: a fresh media connection, every started session restarted (new sid, keyframe). The connect
    /// runs off the caller (the service's event fold).
    func hostRestarted() async {
        guard !stopped else { return }
        reconnect?.cancel()
        reconnect = nil
        relaunching?.cancel()
        relaunching = nil
        restarting?.cancel()
        await closeMedia()
        restarting = Task { await self.restartStarted() }
    }

    /// The host is gone: media closed. `restarting` (a relaunch follows): sessions kept, restarted at the next `ready`.
    /// `fused` (no `ready` until `recover()`): every started session ends `hostUnavailable`; unstarted ones stay (a later
    /// start finds no host and ends the same way).
    /// `restarting` with started sessions: nothing else would relaunch the host (no request may come while a viewer only
    /// watches), so one kick after `relaunchDelay` (the client's `restartDelay`) relaunches it; its `ready` restarts
    /// them; a failed kick ends them `hostUnavailable`.
    func hostLost(fused: Bool) async {
        reconnect?.cancel()
        reconnect = nil
        restarting?.cancel()
        restarting = nil
        relaunching?.cancel()
        relaunching = nil
        await closeMedia()
        guard fused else {
            scheduleRelaunch()
            return
        }
        for (key, value) in sessions where value.started { end(key, .hostUnavailable, notify: true) }
    }

    private func scheduleRelaunch() {
        guard !stopped, sessions.values.contains(where: \.started) else { return }
        let clock = clock, delay = relaunchDelay
        relaunching = Task {
            do { try await clock.sleep(for: delay) } catch { return }
            await self.relaunchNow()
        }
    }

    private func relaunchNow() async {
        guard !Task.isCancelled, !stopped else { return }
        do {
            try await host.relaunch()
        } catch {
            // The relaunch failed (fused, no app, stopped): no `ready` will restart them.
            guard !Task.isCancelled, !stopped else { return }
            for (key, value) in sessions where value.started && value.sid == nil { end(key, .hostUnavailable, notify: true) }
        }
        // A `ready`/`host.lost` meanwhile cancelled this one (and may have scheduled another): leave theirs.
        if !Task.isCancelled { relaunching = nil }
    }

    /// Final: every session ended `stopped`; later attaches `browserUnavailable`.
    func stop() async {
        guard !stopped else { return }
        stopped = true
        reconnect?.cancel()
        reconnect = nil
        relaunching?.cancel()
        relaunching = nil
        restarting?.cancel()
        wakeups.values.forEach { $0.cancel() }
        for key in sessions.keys { end(key, .stopped, notify: true) }
        await controlsSent()
        ticker?.cancel()
        ticker = nil
        connecting?.cancel()
        await closeMedia()
    }

    // MARK: Sessions

    /// Ends the session: host encoder stopped, id released, the ended envelope to the viewer when `notify` and started.
    private func end(_ key: Key, _ reason: BrowserMediaEndReason, notify: Bool) {
        guard let session = sessions.removeValue(forKey: key) else { return }
        remember(session)
        starting.removeValue(forKey: key)?.task.cancel()
        streams[StreamKey(connection: key.connection, streamID: session.streamID)] = nil
        if !hasPageSessions(key.tab) {
            pageGenerations[key.tab] = nil
            crashGenerations[key.tab] = nil
        }
        if let sid = session.sid { retire(sid, stopHost: true) }
        ids.release(connection: key.connection, id: session.streamID)
        if notify, let send = session.send,
           let frame = try? Envelope.browserMediaEnded(BrowserMediaEnded(tabID: key.tab, streamID: session.streamID, reason: reason)).frame() {
            // Off the actor, best effort (like `LaneDelivery.stop`): a dead connection must not hold this up.
            Task { try? await send(frame) }
        }
        stopTickerIfIdle()
    }

    /// Before the session's first encoder: where its viewer's last video got.
    private func resume(_ key: Key, viewer: String) {
        sessions[key]?.viewer = viewer
        guard let session = sessions[key], let link = links[viewer], laneClock.elapsed() - link.at <= Self.linkLasts else { return }
        sessions[key]?.sender = BrowserMediaSender(limits: limits, bitrate: link.bitrate)
        sessions[key]?.tier = BrowserVideoTier(available: session.params.codecs.contains(.hevc444), resumes: link.fullColour)
    }

    private func remember(_ session: Session) {
        let now = laneClock.elapsed()
        links = links.filter { now - $0.value.at <= Self.linkLasts }
        guard let start = session.startedAt, now - start >= Self.linkMeasured else { return }
        links[session.viewer] = Link(bitrate: min(session.sender.bitrate, Self.linkBitrate), fullColour: session.tier.isFullColour, at: now)
    }

    private func retire(_ sid: String, stopHost: Bool) {
        sids[sid] = nil
        holdSent[sid] = nil
        if stopHost { enqueue(.send(.stop(sid: sid))) }
    }

    /// A new host encoder for a started session: the old sid stops, the sender restarts (generation + 1, need keyframe)
    /// before any record of the new sid, the outbox and config go. `switching`: the session's tier changed (else it starts
    /// over at H.264).
    private func startEncoder(_ key: Key, switching: Bool = false) {
        guard var session = sessions[key], session.started, media != nil else { return }
        let old = session.sid
        if let old, !switching { retire(old, stopHost: true) }
        if !switching { session.tier.restarted() }
        nextSid += 1
        let sid = "m\(nextSid)"
        session.sender.encoderRestarted()
        session.sid = sid
        if session.startedAt == nil { session.startedAt = laneClock.elapsed() }
        session.parked = false
        session.switchingSince = switching ? laneClock.elapsed() : nil
        session.outbox = []
        session.still.cancel()
        session.configKey = nil
        sessions[key] = session
        sids[sid] = key
        enqueue(.send(.encode(tab: session.hostTab, sid: sid, bitrate: session.sender.bitrate, fps: session.params.maxFps,
                              maxPixels: session.params.maxPixels, stills: session.params.stills == true,
                              fullColour: session.tier.isFullColour)))
        // After the new one: a tab without an encoder stops casting.
        if let old, switching { retire(old, stopHost: true) }
    }

    private func restartStarted() async {
        guard sessions.values.contains(where: \.started) else { return }
        let connected = await connectMedia()
        // Replaced by a newer restart, or the host was lost meanwhile: that one decides.
        guard !Task.isCancelled else { return }
        if connected != .connected {
            // No host right now but one is due (a crash whose `host.lost` folds later, or a new host whose `ready` has not
            // folded yet): kept, that `ready` (after the relaunch kick) restarts them. A refusal or no host to come ends them.
            let due = connected == .noHost ? await host.mayRecover() : false
            guard !Task.isCancelled, !due else { return }
            for (key, value) in sessions where value.started { end(key, .hostUnavailable, notify: true) }
            return
        }
        for (key, value) in sessions where value.started { startEncoder(key) }
    }

    private func perform(_ actions: [BrowserMediaSender.Action], _ key: Key) {
        guard let session = sessions[key], let sid = session.sid else { return }
        for action in actions {
            switch action {
            case .hold: enqueue(.hold(sid: sid))
            case .rate(let bitrate): enqueue(.send(.rate(sid: sid, bitrate: bitrate, fps: session.params.maxFps)))
            case .keyframe: enqueue(.send(.keyframe(sid: sid)))
            case .refresh: enqueue(.send(.refresh(sid: sid)))
            case .ltr(let tokens):
                var rest = tokens[...]
                while !rest.isEmpty {
                    enqueue(.send(.ltr(sid: sid, tokens: Array(rest.prefix(HostMediaCodec.maxLtrTokens)))))
                    rest = rest.dropFirst(HostMediaCodec.maxLtrTokens)
                }
            }
        }
    }

    private func holdBytes(_ session: Session) -> Int {
        let window = Double(limits.holdWindow.components.seconds) + Double(limits.holdWindow.components.attoseconds) / 1e18
        return Int(Double(session.sender.bitrate) * window / 8)
    }

    // MARK: Host records

    private func received(_ record: HostMediaRecord, generation: Int) async {
        recordsSeen += 1
        guard generation == mediaGeneration, let key = sids[record.sid], var session = sessions[key] else { return }
        if record.isEnded {
            await ended(key, sid: record.sid, reason: String(decoding: record.payload, as: UTF8.self))
            return
        }
        guard session.started, !session.parked, session.send != nil else { return }
        session.switchingSince = nil
        let now = laneClock.elapsed()
        if record.isStill {
            guard session.params.stills == true else { return }
            session.still.offer(record, bitrate: session.sender.bitrate)
            sessions[key] = session
            deliver(key)
            return
        }
        session.still.videoCame(content: record.content)
        // A slow viewer (the host may encode a few frames past a `hold`): the queue holds at most the hold budget plus one
        // frame; past that frames go and a keyframe is due.
        if session.queuedBytes > holdBytes(session) {
            let actions = session.sender.overflowed(now: now)
            sessions[key] = session
            perform(actions, key)
            return
        }
        let (outgoing, actions) = session.sender.admit(record, generation: session.sender.generation, now: now,
                                                          linkShared: session.still.isOnLink(now: now))
        if let outgoing { session.outbox.append(outgoing) }
        sessions[key] = session
        perform(actions, key)
        deliver(key)
    }

    /// The host ended `sid` (it is retired host-side: no `stop`). `tabClosed` with the tab alive = renderer crash: parked
    /// until the page is back; else `unknownTab`/`tabClosed` → `tabGone`, anything else → `hostUnavailable`.
    private func ended(_ key: Key, sid: String, reason: String) async {
        retire(sid, stopHost: false)
        sessions[key]?.sid = nil
        guard let token = sessions[key]?.token else { return }
        // Full colour it can't encode, or no room for a second encoder while switching: this viewer goes on with H.264.
        if reason != "tabClosed", reason != "unknownTab", let session = sessions[key], session.tier.isFullColour || session.switchingSince != nil {
            if session.tier.isFullColour { sessions[key]?.tier.encoderFailed() }
            startEncoder(key)
            return
        }
        // The inspector's surface went (closed, its page crashed, destroyed): so did its stream, never parked (#418). Gone
        // without its `inspector.closed` (`unknownTab`): the service ends that inspector too.
        if key.surface == .inspector, let epoch = sessions[key]?.inspectorEpoch {
            end(key, reason == "tabClosed" || reason == "unknownTab" ? .tabGone : .hostUnavailable, notify: true)
            if reason == "unknownTab" { await host.inspectorGone(tab: key.tab, epoch: epoch) }
            return
        }
        switch reason {
        case "tabClosed":
            let page = pageGenerations[key.tab] ?? 0
            let live = await host.isLive(tab: key.tab)
            guard var session = sessions[key], session.token == token, session.sid == nil else { return }
            guard live else {
                end(key, .tabGone, notify: true)
                return
            }
            session.parked = true
            session.outbox = []
            session.still.cancel()
            sessions[key] = session
            // The page came back while `isLive` ran, or before this record (its `ctx` after the `tab.crashed`): that
            // `pageReady` saw no parked session.
            let current = pageGenerations[key.tab] ?? 0
            let backSinceCrash = crashGenerations[key.tab].map { current > $0 } ?? false
            if current != page || backSinceCrash {
                if backSinceCrash { crashGenerations[key.tab] = nil }
                restartParked([key])
            }
        case "unknownTab":
            end(key, .tabGone, notify: true)
        default:
            end(key, .hostUnavailable, notify: true)
        }
    }

    // MARK: Delivery

    private func deliver(_ key: Key) {
        while var session = sessions[key], !session.inFlight, let send = session.send, !session.outbox.isEmpty {
            let next = session.outbox.removeFirst()
            let record = next.record
            var payload = record.payload
            var frames: [Frame] = []
            var config: ConfigKey?
            if record.isKeyframe {
                guard let split = HostMediaCodec.splitParameterSets(record.payload, hevc: record.isHEVC) else {
                    dropUndeliverable(key, session, seq: next.seq)
                    continue
                }
                payload = split.rest
                config = ConfigKey(codec: record.isHEVC ? .hevc444 : .h264, width: record.width, height: record.height, sets: split.sets)
            }
            guard payload.count <= SimulatorWire.maxFramePayload else {
                dropUndeliverable(key, session, seq: next.seq)
                continue
            }
            if let config, config != session.configKey {
                frames.append(SimulatorLaneMessage.config(codec: config.codec, pixelWidth: config.width, pixelHeight: config.height, displayScale: 1,
                                                          orientationDegrees: 0, epoch: session.epoch, parameterSets: config.sets)
                    .frame(streamID: session.streamID))
                session.configKey = config
            }
            frames.append(SimulatorLaneMessage.frame(seq: next.seq, keyframe: record.isKeyframe, ptsUs: record.ptsUs, payload: payload,
                                                     refresh: record.isRefresh, region: record.crop,
                                                     content: session.params.stills == true ? record.content : nil)
                .frame(streamID: session.streamID))
            sendInFlight(frames, key, session, via: send)
            return
        }
        deliverStill(key)
    }

    /// A piece of the still, only when nothing of the video waits or is held back.
    private func deliverStill(_ key: Key) {
        guard var session = sessions[key], !session.inFlight, session.outbox.isEmpty, !session.sender.held, let send = session.send,
              let piece = session.still.next(epoch: session.epoch, now: laneClock.elapsed()) else { return }
        sessions[key] = session
        sendInFlight([SimulatorLaneMessage.still(piece).frame(streamID: session.streamID)], key, session, via: send)
    }

    private func sendInFlight(_ frames: [Frame], _ key: Key, _ session: Session, via send: @escaping LaneSend) {
        sessions[key] = session
        sessions[key]?.inFlight = true
        let token = session.token, timeout = stallTimeout, clock = laneClock
        Task {
            let outcome = await LaneDelivery.send(frames, via: send, within: timeout, clock: clock)
            self.delivered(key, token: token, outcome)
        }
    }

    /// A frame that can't go out (oversize, malformed keyframe): with the deltas queued behind it up to the next queued
    /// keyframe (undecodable without it), discarded from the outbox and the sender (no phantom unacked bytes); a
    /// keyframe asked unless one is queued.
    private func dropUndeliverable(_ key: Key, _ session: Session, seq: UInt32) {
        var session = session
        let cut = session.outbox.firstIndex(where: \.record.isKeyframe) ?? session.outbox.endIndex
        let purged = session.outbox[..<cut].map(\.seq)
        session.outbox.removeFirst(cut)
        let actions = session.sender.discard(seqs: [seq] + purged, keyframeQueued: !session.outbox.isEmpty, now: laneClock.elapsed())
        sessions[key] = session
        perform(actions, key)
    }

    private func delivered(_ key: Key, token: Int, _ outcome: LaneSendOutcome) {
        guard sessions[key]?.token == token else { return }
        sessions[key]?.inFlight = false
        switch outcome {
        case .sent: deliver(key)
        case .stalled: end(key, .stalled, notify: true)
        case .failed: end(key, .detached, notify: false)
        }
    }

    // MARK: Pacing

    private func ensureTicker() {
        guard ticker == nil else { return }
        let clock = clock
        ticker = Task {
            var count = 0
            while !Task.isCancelled {
                do { try await clock.sleep(for: Self.tick) } catch { return }
                count += 1
                self.tick(rate: count.isMultiple(of: 2))
            }
        }
    }

    private func stopTickerIfIdle() {
        guard !sessions.values.contains(where: \.started) else { return }
        ticker?.cancel()
        ticker = nil
    }

    private func tick(rate: Bool) {
        let now = laneClock.elapsed()
        for key in Array(sessions.keys) {
            guard var session = sessions[key], session.started, session.sid != nil else { continue }
            let unacked = session.sender.unackedCount
            var actions = session.sender.pace(now: now)
            // An abandon dropped every unacked frame: queued ones are deltas of that gap (useless until the recovery
            // frame the sender now waits for), so they go too.
            if unacked > 0, session.sender.unackedCount == 0, !actions.isEmpty { session.outbox = [] }
            session.still.dropIfSlow(now: now)
            if rate { actions += session.sender.rateTick(now: now) }
            let switched = session.tier.update(bitrate: session.sender.bitrate, giveUps: session.sender.giveUps,
                                               carries: session.sender.carriesFullColour, isMoving: session.sender.isMoving(now: now), now: now)
            // An encoder that starts but gives nothing would leave the viewer on the last picture.
            let silent = session.tier.isFullColour && session.switchingSince.map { now - $0 >= Self.switchDeadline } == true
            if silent { session.tier.encoderFailed() }
            sessions[key] = session
            if switched || silent {
                startEncoder(key, switching: true)  // the actions were for the old encoder
            } else {
                perform(actions, key)
            }
        }
    }

    // MARK: Media connection

    /// Single flight; `.connected` once a media connection runs.
    private func connectMedia() async -> Connect {
        if media != nil { return .connected }
        guard !stopped else { return .refused }
        if let connecting { return await connecting.value }
        let task = Task { await self.openMediaNow() }
        connecting = task
        return await task.value
    }

    private func openMediaNow() async -> Connect {
        defer { connecting = nil }
        let opened: (any BrowserHostMediaConnection)?
        do { opened = try await host.openMedia() } catch { return .refused }
        guard let opened else { return .noHost }
        guard !stopped, media == nil else {
            await opened.close()
            return media != nil ? .connected : .refused
        }
        mediaGeneration += 1
        let generation = mediaGeneration
        media = opened
        mediaConnects += 1
        reader = Task {
            for await record in opened.records { await self.received(record, generation: generation) }
            await self.mediaLost(generation: generation)
        }
        return .connected
    }

    /// The media connection ended under us (EOF, backpressure, a failed send): sessions kept, one reconnect after
    /// `reconnectDelay` restarts them.
    private func mediaLost(generation: Int) async {
        guard generation == mediaGeneration, media != nil else { return }
        await closeMedia()
        guard !stopped, sessions.values.contains(where: \.started), reconnect == nil else { return }
        let clock = clock, delay = reconnectDelay
        reconnect = Task {
            do { try await clock.sleep(for: delay) } catch { return }
            await self.reconnectNow()
        }
    }

    private func reconnectNow() async {
        reconnect = nil
        guard !stopped, media == nil else { return }
        await restartStarted()
    }

    private func closeMedia() async {
        guard let old = media else { return }
        media = nil
        mediaGeneration += 1
        controls = []
        holdSent = [:]
        reader?.cancel()
        reader = nil
        for key in Array(sessions.keys) {
            if let sid = sessions[key]?.sid { sids[sid] = nil }
            sessions[key]?.sid = nil
            sessions[key]?.outbox = []
        }
        await old.close()
    }

    // MARK: Host controls

    private func enqueue(_ control: Control) {
        guard media != nil else { return }
        controls.append(control)
        guard pump == nil else { return }
        pump = Task { await self.drain() }
    }

    private func drain() async {
        while !controls.isEmpty {
            let next = controls.removeFirst()
            guard let media else {
                controls = []
                break
            }
            let generation = mediaGeneration
            let control: HostMediaControl
            switch next {
            case .send(let value):
                control = value
            case .hold(let sid):
                guard let key = sids[sid], let on = sessions[key]?.sender.held, holdSent[sid, default: false] != on else { continue }
                holdSent[sid] = on
                control = .hold(sid: sid, on: on)
            }
            do {
                try await media.send(control)
            } catch BrowserHostError.host {
                // Refused locally (`HostMediaControl.isValid`: nothing written): that control is dropped, the
                // connection is fine.
                continue
            } catch {
                await mediaLost(generation: generation)
            }
        }
        pump = nil
    }
}
