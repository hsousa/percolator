import Foundation
import OSLog
import PercolatorProtocol
import Synchronization

/// One client link's lifecycle in the persisted system log (#1257, category `links`, notice level): accepted or admitted,
/// hello, the welcome's snapshot summary, and the close with its reason, so a stale client mirror can be traced after the
/// fact. Every line names the link (short connection id), its peer (`local pid N`, or the paired device's id and name),
/// and after hello its client kind and protocol version. Never logs tokens, tickets, prompts or paths.
final class LinkTrace: Sendable {
    /// Why the link ended; the first one recorded wins (whoever cancels a transport records why before cancelling).
    enum End: Equatable, Sendable {
        case peerClosed
        /// Its hub subscription was cut off: the client read events too slowly (`EventHub` logs how many were pending).
        case eventOverflow
        case eventSendFailed
        case protocolError(ProtocolError.Code)
        case transportError(String)
        /// The daemon cancelled the link for no reason recorded here (a session stream's send failed, say).
        case closedByDaemon
        /// A remote link said no hello (or no hello again once approved) in time.
        case helloTimeout
        case daemonStopping
        case deviceRevoked
        case remoteAccessOff
        /// The remote listener's addresses changed (bind, networks, port) with remote access still on.
        case remoteReconfigured
        case backgroundLimit
        case toolRevoked

        var text: String {
            switch self {
            case .peerClosed: "peer closed"
            case .eventOverflow: "dropped: event overflow (slow consumer)"
            case .eventSendFailed: "dropped: an event send failed (peer gone or stuck)"
            case .closedByDaemon: "closed by the daemon (a stream send failed)"
            case .helloTimeout: "no hello in time"
            case let .protocolError(code): "protocol error \(code.rawValue)"
            case let .transportError(error): "transport error: \(error)"
            case .daemonStopping: "daemon stopping"
            case .deviceRevoked: "device revoked"
            case .remoteAccessOff: "remote access turned off"
            case .remoteReconfigured: "remote addresses changed"
            case .backgroundLimit: "background link limit reached"
            case .toolRevoked: "tool token revoked"
            }
        }
    }

    typealias Sink = @Sendable (String) -> Void

    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "links")
    /// Lines are built from ids, counts, codes and a paired device's own (sanitized) name, so the whole line is public.
    static let system: Sink = { logger.notice("\($0, privacy: .public)") }

    private struct State {
        var peer: String
        var client: String?
        var end: End?
        var closed = false
    }

    let connection: UUID
    private let sink: Sink
    private let state: Mutex<State>

    init(connection: UUID, kind: ConnectionKind, peer: PeerProcess?, sink: @escaping Sink = LinkTrace.system) {
        self.connection = connection
        self.sink = sink
        let peerText = switch kind {
        case .local: peer.map { "local pid \($0.pid)" } ?? "local"
        case .remote: "remote"
        }
        state = Mutex(State(peer: peerText))
    }

    /// `link 1a2b3c4d`: how `EventHub` names this link's subscription.
    var label: String { "link \(connection.uuidString.prefix(8).lowercased())" }

    private func log(_ message: String) {
        let prefix = state.withLock { state in
            [state.peer, state.client].compactMap(\.self).joined(separator: " ")
        }
        sink("\(label) [\(prefix)]: \(message)")
    }

    /// A local connection is being served.
    func accepted() { log("accepted") }

    /// A remote connection passed the gate as `device`.
    func admitted(_ device: Device) {
        let name = DeviceName.sanitized(device.name)
        state.withLock { $0.peer = "device \(device.id) \"\(name)\"" }
        log("admitted")
    }

    func hello(_ hello: Hello) {
        let window = hello.minimumPeer.map { " (accepts \($0)+)" } ?? ""
        state.withLock { $0.client = "\(hello.clientKind.rawValue) v\(hello.protocolVersion)" }
        log("hello\(window)")
    }

    /// The hello's answer: a welcome's snapshot summary, or why there was none.
    func answered(_ response: Response) {
        switch response {
        case let .welcome(welcome): log(Self.summary(welcome))
        case let .failure(error): log("hello refused: \(error.code.rawValue)")
        default: log("hello answered without a welcome")
        }
    }

    /// Records why the link is ending unless a reason already is.
    func mark(_ end: End) {
        state.withLock { if $0.end == nil { $0.end = end } }
    }

    /// Logs the close once, with the recorded reason or `fallback`.
    func closed(otherwise fallback: End) {
        let end: End? = state.withLock { state in
            guard !state.closed else { return nil }
            state.closed = true
            if state.end == nil { state.end = fallback }
            return state.end
        }
        guard let end else { return }
        log("closed: \(end.text)")
    }

    /// `welcome seq 12 epoch 1a2b3c4d: 2 projects, 5 sessions; slash commands h:p1 claude 120 codex 40, h:p2 none`.
    static func summary(_ welcome: Welcome) -> String {
        let snapshot = welcome.snapshot
        let epoch = welcome.epoch.map { " epoch \($0.prefix(8).lowercased())" } ?? ""
        let commands = snapshot.projects.sorted { $0.id.description < $1.id.description }.map { project in
            "\(project.id) \(commandCounts(project.slashCommands))"
        }
        let counts = "\(snapshot.projects.count) projects, \(snapshot.sessions.count) sessions"
        let list = commands.isEmpty ? "" : "; slash commands \(commands.joined(separator: ", "))"
        return "welcome seq \(welcome.seq)\(epoch): \(counts)\(list)"
    }

    /// `claude 120 codex 40`, providers sorted; `none` when no provider listed any.
    static func commandCounts(_ commands: [ProviderID: [String]]?) -> String {
        guard let commands, !commands.isEmpty else { return "none" }
        return commands.keys.sorted { $0.rawValue < $1.rawValue }
            .map { "\($0.rawValue) \(commands[$0]?.count ?? 0)" }
            .joined(separator: " ")
    }
}

/// The served side of a link as its streams see it (#1257): a `cancel()` from any of them (a stream whose send failed, a
/// deadline) records `end` first, so the close isn't logged as the peer hanging up. Everything else forwards.
final class TracedTransport: FrameTransport, Sendable {
    let base: any FrameTransport
    private let trace: LinkTrace?
    private let end: LinkTrace.End

    init(_ base: any FrameTransport, trace: LinkTrace?, end: LinkTrace.End = .closedByDaemon) {
        self.base = base
        self.trace = trace
        self.end = end
    }

    var frames: AsyncThrowingStream<Frame, any Error> { base.frames }
    var maxPayloadLength: Int { base.maxPayloadLength }
    func start() async throws { try await base.start() }
    func send(_ frame: Frame) async throws { try await base.send(frame) }
    func checkAlive() async -> Bool { await base.checkAlive() }
    func tolerateSilence(_ tolerated: Bool) { base.tolerateSilence(tolerated) }

    func cancel() {
        trace?.mark(end)
        base.cancel()
    }
}
