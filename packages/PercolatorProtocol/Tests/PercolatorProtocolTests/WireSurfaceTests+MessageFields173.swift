import Foundation
@testable import PercolatorProtocol

/// Version 173's message field pins (#1253): 172's plus `VersionMismatch.backgroundTasks`.
extension WireSurfaceTests {
    static let messageFieldSurfaces173: [String: [String]] = messageFieldSurfaces172.merging([
        "VersionMismatch": ["backgroundTasks", "busyAgents", "daemonVersion", "drain", "minimumPeer", "protocolVersion", "runningTerminals"],
    ]) { _, added in added }

    /// The keys of 173's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields173() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "VersionMismatch": keys(VersionMismatch(
                daemonVersion: "v", protocolVersion: 173, runningTerminals: 1, busyAgents: 2, backgroundTasks: 3,
                drain: DaemonDrain(action: .quit, blockers: []), minimumPeer: 160)),
        ]
    }
}
