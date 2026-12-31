import CryptoKit
import Foundation
import OSLog
import PercolatorProtocol

/// The remote gate of `DaemonServer`: the Noise handshake, the paired-device check and an unknown device's pending
/// pairing, plus what a remote connection may see (the local-only stopping notice, session topics).
extension DaemonServer {
    /// What one connection's served loop needs, past any gate.
    struct Served: Sendable {
        let handler: any RequestHandling
        let hub: EventHub
        let conversations: (any ConversationSubscribing)?
        let terminals: (any TerminalAttaching)?
        let diffs: (any DiffSubscribing)?
        let files: (any FilesServing)?
        let ports: (any PortSubscribing)?
        /// Host notifications (#177); nil: `notifications.subscribe` is refused.
        let notifications: (any NotificationSubscribing)?
        /// Client activity for push routing (#1127); nil: `client.activity` is accepted and dropped.
        let activity: AwayGate?
        let slots: (any SlotSubscribing)?
        let sessions: (any SessionResolving)?
        let attachments: AttachmentService?
        /// Simulator video lanes (#289); nil: lane data frames are ignored.
        let simulatorLanes: SimulatorLanes?
        /// Pushed simulator state (#290); nil: `simulator.subscribe` answers `simulatorUnavailable`.
        let simulatorStates: (any SimulatorStateSubscribing)?
        /// Browser video (#317); nil: browser media data frames are ignored.
        let browserMedia: BrowserMedia?
        /// The connection's video stream ids (simulator lanes + browser media) and their owners.
        let videoStreams: VideoStreamIDs?
        let connectionID: UUID
        let streamStopTimeout: Duration
        /// Times `streamStopTimeout` (tests drive it).
        let clock: any Clock<Duration>
        let kind: ConnectionKind
        /// Where a remote connection's welcome gets its `routes`.
        let remote: RemoteService?
        /// Validates a `.tool` hello's token (nil: every `.tool` hello is refused).
        let toolTokens: ToolTokenRegistry?
        /// Redeems a local hello's person ticket and marks the connection (nil: no connection is ever the person).
        let persons: PersonConnections?
        /// The paired device this connection was admitted as (nil: local, or not yet admitted).
        let deviceID: @Sendable () -> String?
        /// Marks the connection backgrounded (true) or not (#1196): see `DaemonServer.setBackgrounded`.
        let backgrounded: @Sendable (Bool) -> Void
        /// This link's lifecycle in the persisted log (#1257).
        var trace: LinkTrace?
        /// The local peer's pid read at accept, for the log only (#561); nil for remote or adopted connections.
        var peerPID: Int32?
    }

    /// Events only local connections receive: the daemon's stopping notice (a paired device may not stop the daemon) and
    /// `browser.viewer` (#323: cursor/caret/keys of a `CALayerHost` on this Mac).
    static func isLocalOnly(_ event: Event) -> Bool {
        switch event {
        case .daemonStopping, .browserViewer: true
        default: false
        }
    }

    /// The answer to a request frame that didn't decode: `unsupported` for a method this daemon doesn't know (a newer
    /// client missed a `ProtocolFeature` gate, ADR 0036), else `invalidRequest`.
    static func undecodableRequest(_ error: any Error) -> ProtocolError {
        if let unknown = error as? UnknownRequestMethod {
            return ProtocolError(code: .unsupported, message: "This host's Percolator doesn't know \(unknown.method.prefix(128))")
        }
        return ProtocolError(code: .invalidRequest, message: "Malformed request")
    }

    /// `BrowserTab.contextID` (#319) and its inspector's (#416) name `CALayerHost` contexts on this Mac: remote and tool
    /// connections get the event without them.
    static func withoutBrowserContext(_ event: Event) -> Event {
        switch event {
        case .sessionUpserted(let session):
            return .sessionUpserted(session.withoutBrowserContext)
        case .browserTabState(var state):
            state.tab = state.tab.withoutContext
            return .browserTabState(state)
        default:
            return event
        }
    }

    /// Events that show a browser page (#520): `contextID` carriers and `browser.viewer`. An unverified local client gets
    /// the first without `contextID` (it could host the page's pixels) and never the second (keys, menus, prompts), nor
    /// `browser.agentPointer`, `browser.notes` and `simulator.notes` (what the person wrote and the page's or app's text).
    static func showsBrowserPage(_ event: Event) -> Bool {
        switch event {
        case .sessionUpserted, .browserTabState, .browserViewer, .browserAgentPointer, .browserSectionAction, .browserNotes, .simulatorNotes: true
        default: false
        }
    }

    /// The frame a connection sends for a hub event (#630), nil when it gets none: a remote one gets `devices` marked for
    /// its device; remote, scoped (tool) and unverified local ones get no `contextID`, the last no `browser.viewer`
    /// either; the invitation goes when withheld. A form every connection of
    /// its kind shares comes from `shared` (encoded once); only a per-connection one (a device's own `devices` list, an
    /// invitation removed) is encoded here. `unverifiedLocal` matters only for `showsBrowserPage` events,
    /// `hidesInvitation` only for one `withoutInvitation` strips (callers ask the async gates for those alone).
    /// The session whose topic a hub event needs on a remote connection, nil for one every connection gets: a panel's
    /// view is a per-session stream (#1416) like an agent's or a terminal's, and so are a tab's notes (#1644)
    /// and its agent's cursor (#1682).
    static func topicOwner(of event: Event) -> SessionID? {
        switch event {
        case .panelView(let view): view.sessionID
        case .browserNotes(let notes): notes.sessionID
        case .browserAgentPointer(let event): event.sessionID
        case .browserSectionAction(let action): action.sessionID
        case .simulatorNotes(let notes): notes.sessionID
        default: nil
        }
    }

    static func eventFrame(
        _ shared: SharedEvent, remote: Bool, scoped: Bool, unverifiedLocal: Bool, hidesInvitation: Bool, deviceID: () -> String?
    ) throws -> Frame? {
        let event = shared.sequenced.event
        let unverifiedPage = unverifiedLocal && showsBrowserPage(event)
        if unverifiedPage {
            switch event {
            case .browserViewer, .browserAgentPointer, .browserSectionAction, .browserNotes, .simulatorNotes: return nil
            default: break
            }
        }
        var own: Event?
        if remote, case .devicesUpdated(let devices) = event { own = .devicesUpdated(markCurrent(devices, deviceID: deviceID())) }
        if scoped, case .hostSettingsUpdated(let settings) = event { own = .hostSettingsUpdated(ToolScope.redacted(settings)) }
        if hidesInvitation, let stripped = withoutInvitation(own ?? event) { own = stripped }
        let stripsContext = remote || scoped || unverifiedPage
        guard let own else { return try shared.frame(stripsContext ? .withoutBrowserContext : .full) }
        let seen = SequencedEvent(seq: shared.sequenced.seq, event: stripsContext ? withoutBrowserContext(own) : own)
        return try Envelope.event(seen).frame()
    }

    /// A request's answer as this connection gets it: a remote one's `devices` marked for its device, remote and scoped
    /// (tool) ones without `contextID`, a tool's panel view without the hosts the person allowed (ADR 0071).
    static func asSeen(_ response: Response, remote: Bool, scoped: Bool, deviceID: () -> String?) -> Response {
        var response = response
        if remote, case .devices(let devices) = response { response = .devices(markCurrent(devices, deviceID: deviceID())) }
        if scoped, case .panelView(var view) = response {
            view.imageHosts = nil
            return .panelView(view)
        }
        return remote || scoped ? withoutBrowserContext(response) : response
    }

    /// Same for answers that carry sessions.
    static func withoutBrowserContext(_ response: Response) -> Response {
        switch response {
        case .session(let session):
            return .session(session.withoutBrowserContext)
        case .sessionCreated(var created):
            created.session = created.session.withoutBrowserContext
            return .sessionCreated(created)
        case .welcome(var welcome):
            welcome.snapshot.sessions = welcome.snapshot.sessions.map(\.withoutBrowserContext)
            return .welcome(welcome)
        default:
            return response
        }
    }

    /// Whether `RemoteStatus.invitation` (the link's secret, #514) is withheld from this connection: always from a tool,
    /// never from a paired device (the person, ADR 0005), and from a local client only while the person-only gate is on
    /// and it isn't ticket-verified (gate off: every client keeps today's authority, `invitation.create` included).
    static func hidesInvitation(remote: Bool, scoped: Bool, connection: UUID, persons: PersonConnections?) async -> Bool {
        if scoped, !remote { return true }
        return await isUnverifiedLocal(remote: remote, scoped: scoped, connection: connection, persons: persons)
    }

    /// A local, non-tool connection the enforcing person gate doesn't know as the person (ADR 0007): its browser requests
    /// act as an agent's (#520) and the invitation secret is withheld (#514). False while the gate is off (every client
    /// keeps today's authority), for a paired device (the person, ADR 0005) and for a tool (scoped on its own).
    static func isUnverifiedLocal(remote: Bool, scoped: Bool, connection: UUID, persons: PersonConnections?) async -> Bool {
        if remote || scoped { return false }
        guard let persons, await persons.isEnforcing else { return false }
        return await !persons.isPerson(connection)
    }

    /// An unverified local client's welcome (#561): flagged `unverified`, without `contextID` (#520).
    static func unverifiedWelcome(_ response: Response) -> Response {
        guard case .welcome(var welcome) = withoutBrowserContext(response) else { return response }
        welcome.unverified = true
        return .welcome(welcome)
    }

    /// Kept in the system log (notice): an app or helper that should have been the person shows why it wasn't (no ticket
    /// in its hello, or one the daemon refused, logged by `PersonConnections.verify`).
    static func logUnverified(_ connection: UUID, kind: ClientKind, ticket: Bool, pid: Int32?) {
        let process = pid.map { "pid \($0)" } ?? "pid unknown"
        let reason = ticket ? "its ticket was refused" : "its hello carried no ticket"
        PersonConnections.logger.notice(
            "connection \(connection.uuidString, privacy: .public) (\(kind.rawValue, privacy: .public), \(process, privacy: .public)) is unverified: \(reason, privacy: .public)"
        )
    }

    /// `event` without the open invitation; nil when it carries none (nothing to ask `hidesInvitation`).
    static func withoutInvitation(_ event: Event) -> Event? {
        guard case .remoteStatusUpdated(var status) = event, status.invitation != nil else { return nil }
        status.invitation = nil
        return .remoteStatusUpdated(status)
    }

    /// `response` without the open invitation (`remote.status`, `remote.configure`); nil when it carries none.
    /// `invitation.create`'s own answer keeps it: its creator was let through the gate.
    static func withoutInvitation(_ response: Response) -> Response? {
        guard case .remoteStatus(var status) = response, status.invitation != nil else { return nil }
        status.invitation = nil
        return .remoteStatus(status)
    }

    /// `devices` with `isCurrent` set on the one `deviceID` names and nil on the others (a local connection has no
    /// device: all nil).
    static func markCurrent(_ devices: [Device], deviceID: String?) -> [Device] {
        devices.map { device in
            var device = device
            device.isCurrent = deviceID != nil && device.id == deviceID ? true : nil
            return device
        }
    }

    static func notSubscribed(_ session: SessionID) -> ProtocolError {
        ProtocolError(code: .notSubscribed, message: "Subscribe to session:\(session) first")
    }

    /// Why a remote connection may not open a stream of `owner`'s session, or nil when it may (or `owner` is unknown, which
    /// the request's own handling answers with `notFound`). Without a resolver nothing can be admitted.
    static func topicRefusal(owner: SessionID?, resolver: (any SessionResolving)?, topics: Set<SessionID>) -> ProtocolError? {
        guard resolver != nil else {
            return ProtocolError(code: .invalidRequest, message: "Streams need a session topic (session:<id>), which this daemon can't resolve")
        }
        guard let owner, !topics.contains(owner) else { return nil }
        return notSubscribed(owner)
    }

    /// The remote gate: Noise handshake as responder, then the paired-device check. A known key goes straight to the
    /// served loop; an unknown one waits in `pendingPairing` until approved (and says hello again) or closed. A handshake
    /// failure, a full adopted cap or a device revoked while being admitted closes the connection.
    /// Past the handshake a deadline bounds how long the connection may go without a welcome, so a silent or
    /// non-hello peer can't hold its limiter ticket: `helloTimeout` for the first valid hello (lifted while a pairing is
    /// pending, which the pairing timeout bounds), then `approvedHelloGrace` after approval for the second.
    static func serveRemote(
        _ base: any FrameTransport, hostKey: Curve25519.KeyAgreement.PrivateKey, ticket: ConnectionLimiter.Ticket,
        remote: RemoteService, gate: VersionGate, served: Served, admitted: @Sendable (String) async -> Bool
    ) async {
        // An invited handshake (#176) asks the open invitation for its PSK, read when it arrives (remote access may have
        // no coordinator yet, or a new one): no coordinator refuses it as invalid.
        let secure = SecureTransport(
            base: base, role: .responder, staticKey: hostKey,
            invitationLookup: { [weak remote] id in await remote?.invitations?.pskLookup(idBytes: id) ?? .refused(.invalid) },
            handshakeTimeout: remote.handshakeTimeout
        )
        do {
            try await secure.start()
        } catch {
            secure.cancel()
            return
        }
        guard let key = secure.peerStaticKey?.rawRepresentation, let hash = secure.handshakeHash else {
            secure.cancel()
            return
        }
        let deadline = ConnectionDeadline(clock: remote.clock, connection: TracedTransport(secure, trace: served.trace, end: .helloTimeout))
        deadline.arm(remote.helloTimeout)
        defer { deadline.close() }
        var frames = secure.frames.makeAsyncIterator()
        var replay: Frame?
        var device = await remote.devices.device(forKey: key)
        if device == nil {
            let gated = TimedSends(base: secure, timeout: remote.gateSendTimeout, clock: remote.gateSendClock)
            // Each plain unknown-key handshake is one online guess at a pairing code: globally capped (#523, ADR 0007).
            // An invited one proved the invitation's PSK, so it isn't a guess.
            let guessAllowed = if secure.invitationID != nil { true } else { await remote.limiter.admitUnknownKey() }
            guard guessAllowed, let (paired, hello) = await pendingPairing(
                gated, frames: &frames, key: key, hash: hash, invitationID: secure.invitationID, source: ticket.source, remote: remote,
                gate: gate, deadline: deadline
            ) else {
                secure.cancel()
                return
            }
            device = paired
            replay = hello
        }
        guard let device, await remote.limiter.authenticated(ticket), await admitted(device.id),
              // Revoked between the lookup and `admitted`: revocation removes first, then disconnects what it finds.
              await remote.devices.device(forKey: key)?.id == device.id else {
            secure.cancel()
            return
        }
        // Known and admitted: the transport's pending caps (message size, unread bytes) lift (#525).
        secure.admit()
        served.trace?.admitted(device)
        await remote.devices.touch(id: device.id, at: Date())
        // Admitted (recorded on the connection, counted by the limiter): local clients see it connected, with its
        // `lastSeen`. Its end is published by `adopt` once the connection is unregistered.
        await remote.connectionsChanged()
        await run(served, on: secure, frames: frames, replaying: replay, welcomed: { deadline.disarm() })
    }

    /// Largest frame payload an unknown device may send while pending (a hello is tiny): a bigger one closes the
    /// connection. A WebSocket transport enforces it already (`SecureTransport.maxUnadmittedPayloadLength`, #525); this
    /// covers any other base.
    static let maxPendingFrameSize = SecureTransport.maxUnadmittedPayloadLength

    /// Redeems a hello's invitation proof (bound to this connection's handshake hash): the paired device, or the failure
    /// to answer the hello with. Only the invitation this connection's invited handshake authenticated (`invitationID`,
    /// #176) can be redeemed: none (a plain handshake) or another id is `invitationInvalid`, and the invitation stays
    /// open. The invitation's result reaches local clients before the new device list.
    private static func redeem(
        _ proof: InvitationProof, hello: Hello, key: Data, hash: Data, invitationID: Data?, remote: RemoteService
    ) async -> Result<Device, ProtocolError> {
        do {
            guard let invitations = remote.invitations, let invitationID, invitationID.base64URL == proof.id else {
                throw ProtocolError(code: .invitationInvalid, message: "This invitation isn't valid.")
            }
            let device = try await invitations.redeem(proof, handshakeHash: hash, deviceName: hello.deviceName, key: key, kind: hello.clientKind)
            await invitations.drainNotices()
            await remote.publishDevices()
            return .success(device)
        } catch {
            // A store error carries file paths: the redeeming peer gets a generic message instead.
            return .failure(error as? ProtocolError ?? ProtocolError(code: .internalError, message: "Couldn't save the device."))
        }
    }

    /// An unknown device's connection: only `hello` is answered (with `pairing`, after the version check); anything
    /// else gets `notPaired`, data frames are ignored and no hub event is sent, only this pairing's `pairing.result`.
    /// Returns the device and the hello frame once a hello finds the key paired (approved: the client says hello
    /// again), or nil to close: denied, expired, busy, or the connection ended (which drops the pending request).
    /// `deadline` is lifted once the pairing is pending and armed with `approvedHelloGrace` once it is approved.
    /// Checks, per hello: version (`gate`, without live counts), then a key paired meanwhile, then this connection's pending pairing (a later hello's
    /// invitation is ignored). Otherwise a hello carrying an invitation redeems it (`InvitationCoordinator`, bound to this
    /// connection's handshake hash and to the invitation its invited handshake authenticated, `invitationID`) without the
    /// pending slot: paired, it is returned like an approved device's hello (a
    /// normal welcome follows); refused (`invitationInvalid`/`Expired`/`Used`, or the store failing), it is answered with
    /// the failure and the connection closes. A hello without one is refused with `notPaired` and closed when
    /// `remote.invitationOnly`, and asks for a pairing otherwise (refused with `pairingPaused` while `source`, the peer's
    /// address, cools down after a denied, expired or dropped pairing, #524). The hello deadline bounds all of it until pending.
    static func pendingPairing(
        _ connection: any FrameTransport, frames: inout AsyncThrowingStream<Frame, any Error>.AsyncIterator, key: Data,
        hash: Data, invitationID: Data?, source: String, remote: RemoteService, gate: VersionGate, deadline: ConnectionDeadline
    ) async -> (Device, Frame)? {
        var pending: PairingInfo?
        var outcomeTask: Task<Void, Never>?
        var result: (Device, Frame)?
        do {
            reading: while let frame = try await frames.next() {
                guard frame.payload.count <= maxPendingFrameSize else { break reading }
                guard frame.kind == .control else { continue }
                let envelope: Envelope
                do {
                    envelope = try Envelope(frame: frame)
                } catch {
                    if let header = EnvelopeHeader(frame: frame), header.type == "req", let id = header.id {
                        try await send(.failure(Self.undecodableRequest(error)), id: id, on: connection)
                    }
                    continue
                }
                guard case let .request(id, request) = envelope else { continue }
                guard case let .hello(hello) = request else {
                    try await send(.failure(ProtocolError(code: .notPaired, message: "This device isn't paired with this Mac.")), id: id, on: connection)
                    continue
                }
                // Versions only (`live: nil`): an unpaired device never learns what runs here.
                if let refusal = gate.refusal(for: hello, live: nil) {
                    try await send(.failure(refusal), id: id, on: connection)
                    continue
                }
                if let device = await remote.devices.device(forKey: key) {
                    result = (device, frame)
                    break reading
                }
                if let pending {
                    try await send(.pairing(pending), id: id, on: connection)
                    continue
                }
                if let proof = hello.invitation {
                    // Never touches the pending slot: answered here, a failure closes the connection.
                    switch await redeem(proof, hello: hello, key: key, hash: hash, invitationID: invitationID, remote: remote) {
                    case .success(let device):
                        // Paired: `serveRemote` handles this hello as a known device's, so the answer is a normal welcome.
                        result = (device, frame)
                    case .failure(let failure):
                        try await send(.failure(failure), id: id, on: connection)
                    }
                    break reading
                }
                if remote.invitationOnly {
                    try await send(.failure(ProtocolError(code: .notPaired, message: "This Mac only accepts invited devices.")), id: id, on: connection)
                    break reading
                }
                let pairing: (info: PairingInfo, outcome: AsyncStream<PairingOutcome>)
                do {
                    pairing = try await remote.pairing.request(
                        deviceName: hello.deviceName, key: key, handshakeHash: hash, kind: hello.clientKind, source: source
                    )
                } catch {
                    // Busy, paused (or shutting down): answer, then close.
                    let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
                    try await send(.failure(failure), id: id, on: connection)
                    break reading
                }
                pending = pairing.info
                // The pairing timeout bounds the wait from here.
                deadline.disarm()
                try await send(.pairing(pairing.info), id: id, on: connection)
                let pairingID = pairing.info.id
                let grace = remote.approvedHelloGrace
                outcomeTask = Task {
                    var outcomes = pairing.outcome.makeAsyncIterator()
                    // Ended without an outcome: the request was dropped (connection gone, shutdown).
                    guard let outcome = await outcomes.next() else {
                        connection.cancel()
                        return
                    }
                    let event = SequencedEvent(seq: 0, event: .pairingResult(PairingResult(id: pairingID, outcome: outcome)))
                    do {
                        try await connection.send(Envelope.event(event).frame())
                    } catch {
                        connection.cancel()
                        return
                    }
                    // Approved: the connection stays open for the client's second hello, for a while.
                    if outcome == .approved { deadline.arm(grace) } else { connection.cancel() }
                }
            }
        } catch {
            // Dropped or sent garbage.
        }
        if result != nil {
            // Paired: the result goes out before the welcome.
            await outcomeTask?.value
        } else {
            outcomeTask?.cancel()
            if let pending { await remote.pairing.connectionGone(id: pending.id) }
        }
        return result
    }
}

extension Request {
    /// The session a `panel.*` request names (#1416); nil for any other request. A remote connection needs its topic.
    var panelSessionID: SessionID? {
        switch self {
        case .panelOpen(let params): params.sessionID
        case .panelSetState(let params): params.sessionID
        case .panelAct(let params): params.sessionID
        case .panelView(let target): target.sessionID
        case .panelTrust(let params): params.sessionID
        case .panelRefresh(let target): target.sessionID
        case .panelList(let params): params.sessionID
        case .panelCheck(let params): params.sessionID
        case .panelChoices(let params): params.sessionID
        case .panelImage(let params): params.sessionID
        case .panelSetImageHost(let params): params.sessionID
        case .panelSetColumns(let params): params.sessionID
        default: nil
        }
    }

    /// The session a `simulator.*` request names; nil for any other request.
    var simulatorSessionID: SessionID? {
        switch self {
        case .simulatorList(let target): target.sessionID
        case .simulatorBoot(let params), .simulatorShutdown(let params), .simulatorAttach(let params),
             .simulatorDetach(let params): params.sessionID
        case .simulatorControl(let params): params.sessionID
        case .simulatorInput(let params): params.sessionID
        case .simulatorPointer(let params): params.sessionID
        case .simulatorScreenshot(let params): params.sessionID
        case .simulatorSubscribe(let target), .simulatorUnsubscribe(let target): target.sessionID
        case .simulatorRecover(let params), .simulatorErase(let params): params.sessionID
        case .simulatorRotate(let params): params.sessionID
        case .simulatorButton(let params): params.sessionID
        case .simulatorOpenTab(let params): params.sessionID
        case .simulatorUITree(let params): params.sessionID
        case .simulatorApp(let params): params.sessionID
        case .simulatorText(let params): params.sessionID
        case .simulatorFold(let params): params.sessionID
        case .simulatorFrameImage(let params): params.sessionID
        case .simulatorEnsure(let params): params.sessionID
        case .simulatorScreenshotRead(let params): params.sessionID
        case .simulatorSetTabDevice(let params): params.sessionID
        case .simulatorKeep(let params): params.sessionID
        case .simulatorServices(let params): params.sessionID
        case .simulatorSetSound(let params): params.sessionID
        case .simulatorNotesList(let target), .simulatorNotesClear(let target): target.sessionID
        case .simulatorNotesAdd(let params): params.sessionID
        case .simulatorNotesEdit(let params): params.sessionID
        case .simulatorNotesRemove(let target): target.sessionID
        case .simulatorNotesSetAgent(let params): params.sessionID
        case .simulatorNotesSend(let params): params.sessionID
        default: nil
        }
    }

    /// `simulator.notes.*` (#1648, ADR 0069): the person's, never a tool connection's nor an unverified local caller's.
    var isSimulatorNotes: Bool {
        switch self {
        case .simulatorNotesList, .simulatorNotesAdd, .simulatorNotesEdit, .simulatorNotesRemove, .simulatorNotesClear, .simulatorNotesSetAgent,
             .simulatorNotesSend: true
        default: false
        }
    }

    /// The device a `simulator.*` request attaches or acts on while held (#1306: a tool's use the automatic pin counts);
    /// nil for list, boot, shutdown, erase, ensure, keep and the tab/stream ones.
    var simulatorHeldUDID: String? {
        switch self {
        case .simulatorAttach(let params), .simulatorRecover(let params), .simulatorUITree(let params): params.udid
        case .simulatorInput(let params): params.udid
        case .simulatorPointer(let params): params.udid
        case .simulatorButton(let params): params.udid
        case .simulatorRotate(let params): params.udid
        case .simulatorText(let params): params.udid
        case .simulatorFold(let params): params.udid
        case .simulatorControl(let params): params.udid
        case .simulatorApp(let params): params.udid
        case .simulatorScreenshot(let params): params.udid
        default: nil
        }
    }
}

/// The remote gate's view of a connection not yet admitted (#525): a send not done within `timeout` cancels the
/// connection (which fails the send), so a peer that stops reading can't stall the gate and hold its pairing slot and
/// limiter ticket.
struct TimedSends: FrameTransport {
    let base: any FrameTransport
    let timeout: Duration
    let clock: any Clock<Duration>

    var frames: AsyncThrowingStream<Frame, any Error> { base.frames }
    var maxPayloadLength: Int { base.maxPayloadLength }
    func start() async throws { try await base.start() }
    func cancel() { base.cancel() }

    func send(_ frame: Frame) async throws {
        let (base, timeout, clock) = (base, timeout, clock)
        let timer = Task {
            do { try await clock.sleep(for: timeout) } catch { return }
            base.cancel()
        }
        defer { timer.cancel() }
        try await base.send(frame)
    }
}
