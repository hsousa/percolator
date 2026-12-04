import Foundation
import PercolatorProtocol

/// What the daemon answers a hello from another protocol version with. The one place the daemon states its protocol
/// window (ADR 0036): the local hello check, `Welcome.protocolVersion|minimumPeer` and the remote listener's pre-pairing
/// check.
struct VersionGate: Sendable {
    let daemonVersion: String
    let protocolVersion: Int
    /// The oldest client protocol accepted.
    let minimumPeer: Int
    /// Read on every local welcome (`Welcome.staleExecutable`, #1259): the daemon passes `ExecutableHealth.runningIsStale`.
    let staleExecutable: @Sendable () -> Bool

    /// `minimumPeer` nil: `ProtocolVersion.minimumPeer` when the daemon speaks `ProtocolVersion.current`, else exact match
    /// (a `ProtocolVersionOverride` daemon, or a test gate at another version, accepts only its own version).
    init(
        daemonVersion: String, protocolVersion: Int, minimumPeer: Int? = nil, staleExecutable: @escaping @Sendable () -> Bool = { false }
    ) {
        self.daemonVersion = daemonVersion
        self.staleExecutable = staleExecutable
        self.protocolVersion = protocolVersion
        self.minimumPeer = minimumPeer.map { ProtocolWindow(current: protocolVersion, minimumPeer: $0).minimumPeer }
            ?? ProtocolVersion.window(speaking: protocolVersion).minimumPeer
    }

    var window: ProtocolWindow { ProtocolWindow(current: protocolVersion, minimumPeer: minimumPeer) }

    /// Whether the windows of `hello` and this daemon overlap (so a caller can skip counting `LiveWork` for a hello that
    /// passes).
    func accepts(_ hello: Hello) -> Bool { window.accepts(hello.window) }

    /// nil when `accepts(hello)`, else `mismatch(for:live:)`.
    func refusal(for hello: Hello, live: LiveWork?) -> ProtocolError? {
        accepts(hello) ? nil : mismatch(for: hello, live: live)
    }

    /// The `versionMismatch` error for a hello that `accepts` refused; its message names the side to update. `live` is
    /// given on the local socket only; every remote connection, paired or not, gets versions only, so it never learns
    /// what runs. `drain` likewise (#494).
    func mismatch(for hello: Hello, live: LiveWork?, drain: DaemonDrain? = nil) -> ProtocolError {
        let outdated = window.outdated(against: hello.window) == .this ? "the daemon is older than the client accepts"
            : "the client is older than the daemon accepts"
        return ProtocolError(
            code: .versionMismatch,
            message: "Daemon speaks protocol \(protocolVersion), client sent \(hello.protocolVersion): \(outdated)",
            mismatch: VersionMismatch(
                daemonVersion: daemonVersion, protocolVersion: protocolVersion,
                runningTerminals: live?.runningTerminals, busyAgents: live?.busyAgents,
                backgroundTasks: live?.backgroundTasks, drain: live == nil ? nil : drain,
                minimumPeer: minimumPeer
            )
        )
    }
}

/// DEBUG-only `PERCOLATOR_PROTOCOL_VERSION_OVERRIDE` (UI tests); nil in Release, unset, or not an integer > 0.
public enum ProtocolVersionOverride {
    public static func value(
        environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild
    ) -> Int? {
        guard debug, let raw = environment["PERCOLATOR_PROTOCOL_VERSION_OVERRIDE"], let version = Int(raw), version > 0 else {
            return nil
        }
        return version
    }

    /// The protocol the daemon executable speaks: the override, else `ProtocolVersion.current` (percolatord doesn't
    /// import PercolatorProtocol).
    public static func protocolVersion(
        environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild
    ) -> Int {
        value(environment: environment, debug: debug) ?? ProtocolVersion.current
    }
}
