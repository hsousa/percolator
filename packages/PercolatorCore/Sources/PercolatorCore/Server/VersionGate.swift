import Foundation
import PercolatorProtocol

/// What the daemon answers a hello from another protocol version with. The one place the daemon states its protocol
/// version: the local hello check, `Welcome.protocolVersion` and the remote listener's pre-pairing check.
struct VersionGate: Sendable {
    let daemonVersion: String
    let protocolVersion: Int

    /// Whether `hello` speaks `protocolVersion` (so a caller can skip counting `LiveWork` for a hello that passes).
    func accepts(_ hello: Hello) -> Bool { hello.protocolVersion == protocolVersion }

    /// nil when `hello` speaks `protocolVersion`, else `mismatch(for:live:)`.
    func refusal(for hello: Hello, live: LiveWork?) -> ProtocolError? {
        accepts(hello) ? nil : mismatch(for: hello, live: live)
    }

    /// The `versionMismatch` error for a hello that `accepts` refused. `live` is given on the local socket only; every
    /// remote connection, paired or not, gets versions only, so it never learns what runs. `drain` likewise (#494).
    func mismatch(for hello: Hello, live: LiveWork?, drain: DaemonDrain? = nil) -> ProtocolError {
        ProtocolError(
            code: .versionMismatch,
            message: "Daemon speaks protocol \(protocolVersion), client sent \(hello.protocolVersion)",
            mismatch: VersionMismatch(
                daemonVersion: daemonVersion, protocolVersion: protocolVersion,
                runningTerminals: live?.runningTerminals, busyAgents: live?.busyAgents, drain: live == nil ? nil : drain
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
