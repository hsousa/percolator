import Foundation
@testable import PercolatorProtocol

/// Version 163's message field pins (#1142, ADR 0036): 162's plus `Hello|Welcome|VersionMismatch.minimumPeer`.
extension WireSurfaceTests {
    static let messageFieldSurfaces163: [String: [String]] = messageFieldSurfaces162.merging([
        "Hello": [
            "clientKind", "deviceName", "invitation", "minimumPeer", "personTicket", "protocolVersion", "restartWhenIdle", "token", "transport",
        ],
        "Welcome": [
            "daemonVersion", "epoch", "hostID", "lanSubnets", "minimumPeer", "protocolVersion", "routes", "seq", "snapshot", "unverified",
        ],
        "VersionMismatch": ["busyAgents", "daemonVersion", "drain", "minimumPeer", "protocolVersion", "runningTerminals"],
    ]) { _, added in added }

    /// The keys of 163's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields163() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let drain = DaemonDrain(action: .quit, blockers: [])
        return try [
            "Hello": keys(Hello(
                protocolVersion: 163, clientKind: .tool, transport: "local", deviceName: "d", invitation: InvitationProof(id: "i", proof: "p"),
                token: "t", personTicket: String(repeating: "a", count: PersonTicket.hexLength), restartWhenIdle: true, minimumPeer: 160)),
            "Welcome": keys(Welcome(
                protocolVersion: 163, daemonVersion: "1", hostID: HostID(rawValue: "h"), snapshot: Snapshot(projects: [], sessions: []), seq: 1,
                epoch: "e", routes: ["ws://a"], unverified: true, lanSubnets: ["10.0.0.0/24"], minimumPeer: 160)),
            "VersionMismatch": keys(VersionMismatch(
                daemonVersion: "v", protocolVersion: 163, runningTerminals: 1, busyAgents: 2, drain: drain, minimumPeer: 160)),
        ]
    }
}
