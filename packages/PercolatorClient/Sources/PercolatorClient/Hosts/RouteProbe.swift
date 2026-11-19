import Foundation
import Network
import PercolatorProtocol
import Synchronization

/// What kind of network an invitation route (`ws://` / `wss://` URL) goes over (#433), from its host alone.
public enum RouteKind: Equatable, Sendable {
    /// Tailscale: 100.64.0.0/10 (CGNAT, which Tailscale assigns), `fd7a:115c:a1e0::/48`, or a `*.ts.net` name.
    case tailscale
    /// Private IPv4 ranges, link-local, unique-local IPv6, or a `.local` (Bonjour) name.
    case localNetwork
    case other

    public init(url: URL) {
        guard let raw = url.host(), !raw.isEmpty else {
            self = .other
            return
        }
        let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if let v4 = IPv4Address(host) {
            self = Self.kind(v4: Array(v4.rawValue))
        } else if let v6 = IPv6Address(host) {
            self = Self.kind(v6: Array(v6.rawValue))
        } else if host.hasSuffix(".ts.net") {
            self = .tailscale
        } else if host.hasSuffix(".local") {
            self = .localNetwork
        } else {
            self = .other
        }
    }

    /// Whether the URL may be probed before the person confirms (#532): only addresses no stranger on the internet can
    /// answer (private/Tailscale IP literals, loopback, `.local`/`localhost`), so a hostile link's connect never tells
    /// its author this device's IP. By address, not `kind`: a `*.ts.net` name may be a public Funnel host.
    public static func probesUnasked(_ url: URL) -> Bool {
        guard let raw = url.host(), !raw.isEmpty else { return false }
        let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if let v4 = IPv4Address(host) {
            let bytes = Array(v4.rawValue)
            return bytes[0] == 127 || kind(v4: bytes) != .other
        }
        if let v6 = IPv6Address(host) { return v6.isLoopback || kind(v6: Array(v6.rawValue)) != .other }
        return host == "localhost" || host.hasSuffix(".local")
    }

    private static func kind(v4 b: [UInt8]) -> RouteKind {
        if b[0] == 100, (64...127).contains(b[1]) { return .tailscale }
        if b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254) {
            return .localNetwork
        }
        return .other
    }

    private static func kind(v6 b: [UInt8]) -> RouteKind {
        if b.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]) { return .tailscale }
        // fe80::/10 link-local, fc00::/7 unique-local.
        if (b[0] == 0xfe && b[1] & 0xc0 == 0x80) || b[0] & 0xfe == 0xfc { return .localNetwork }
        return .other
    }
}

/// Whether an invitation's routes answer, before pairing (#433): a TCP connect to each route's host and port, nothing
/// sent, closed at once. Advisory only: the connect itself decides. Each probe gives up after `timeout`.
public struct RouteProbe: Sendable {
    public struct Endpoint: Equatable, Sendable {
        public let host: String
        public let port: UInt16
    }

    /// True once a connection to the endpoint is open; must return promptly when cancelled.
    public typealias Connect = @Sendable (Endpoint) async -> Bool

    private let timeout: Duration
    private let clock: any Clock<Duration>
    private let connect: Connect

    public init(timeout: Duration = .seconds(3), clock: any Clock<Duration> = ContinuousClock(), connect: @escaping Connect = RouteProbe.tcp) {
        self.timeout = timeout
        self.clock = clock
        self.connect = connect
    }

    /// The URL's host and port (80 for `ws`, 443 for `wss` when it names none); nil without a host.
    public static func endpoint(_ url: URL) -> Endpoint? {
        guard let raw = url.host(), !raw.isEmpty else { return nil }
        let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let port = url.port ?? (url.scheme?.lowercased() == "wss" ? 443 : 80)
        guard let port = UInt16(exactly: port) else { return nil }
        return Endpoint(host: host, port: port)
    }

    public func reachable(_ url: URL) async -> Bool {
        guard let endpoint = Self.endpoint(url) else { return false }
        let connect = connect, clock = clock, timeout = timeout
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { await connect(endpoint) }
            group.addTask {
                try? await clock.sleep(for: timeout)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// Every URL's answer, in order, probed together.
    public func reachable(_ urls: [URL]) async -> [Bool] {
        await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask { (index, await reachable(url)) }
            }
            var answers = Array(repeating: false, count: urls.count)
            for await (index, answer) in group { answers[index] = answer }
            return answers
        }
    }

    /// A plain TCP connect (Network.framework): true at `.ready`; false on failure, on a refusal or no route while
    /// `.waiting`, or once cancelled. Any other wait (the Local Network permission prompt, a path not up yet) keeps
    /// waiting for the timeout.
    /// The host answered no, or there is no route to it: waiting longer changes nothing.
    static func isRefusal(_ error: NWError) -> Bool {
        guard case .posix(let code) = error else { return false }
        return [.ECONNREFUSED, .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN, .ENETDOWN].contains(code)
    }

    /// Plain TCP; a loopback route's local endpoint pinned (`LoopbackSource`, #789).
    static func parameters(forHost host: String) -> NWParameters {
        LoopbackSource.tcpParameters(forHost: host)
    }

    public static let tcp: Connect = { endpoint in
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: parameters(forHost: endpoint.host))
        let resumed = Mutex<CheckedContinuation<Bool, Never>?>(nil)
        @Sendable func finish(_ answer: Bool) {
            resumed.withLock { continuation in
                continuation?.resume(returning: answer)
                continuation = nil
            }
            connection.cancel()
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                resumed.withLock { $0 = continuation }
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: finish(true)
                    case .waiting(let error) where Self.isRefusal(error): finish(false)
                    case .failed, .cancelled: finish(false)
                    default: break
                    }
                }
                connection.start(queue: .global(qos: .utility))
                if Task.isCancelled { finish(false) }
            }
        } onCancel: {
            finish(false)
        }
    }
}
