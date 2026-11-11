import Foundation
@testable import PercolatorProtocol

/// Version 89's message field pins (#494): 88's plus `Hello.restartWhenIdle`, `DaemonShutdownParams.whenIdle`,
/// `VersionMismatch.drain` and the drain types (`DaemonDrain`, `DrainBlocker`, `DaemonDrainEvent`).
extension WireSurfaceTests {
    static let messageFieldSurfaces89: [String: [String]] = messageFieldSurfaces88.merging([
        "Hello": ["clientKind", "deviceName", "invitation", "personTicket", "protocolVersion", "restartWhenIdle", "token", "transport"],
        "DaemonShutdownParams": ["restart", "whenIdle"],
        "VersionMismatch": ["busyAgents", "daemonVersion", "drain", "protocolVersion", "runningTerminals"],
        "DaemonDrain": ["action", "blockerCount", "blockers"],
        "DrainBlocker": ["agentID", "kind", "sessionID", "title"],
        "DaemonDrainEvent": ["drain"],
    ]) { _, added in added }

    /// The keys of 89's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields89() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let blocker = DrainBlocker(kind: .task, sessionID: Self.session.id, agentID: Self.agent, title: "t")
        let drain = DaemonDrain(action: .quit, blockers: [blocker])
        return try [
            "Hello": keys(Hello(
                protocolVersion: 89, clientKind: .tool, transport: "local", deviceName: "d", invitation: InvitationProof(id: "i", proof: "p"), token: "t",
                personTicket: String(repeating: "a", count: PersonTicket.hexLength), restartWhenIdle: true)),
            "DaemonShutdownParams": keys(DaemonShutdownParams(restart: true, whenIdle: true)),
            "VersionMismatch": keys(VersionMismatch(daemonVersion: "v", protocolVersion: 89, runningTerminals: 1, busyAgents: 2, drain: drain)),
            "DaemonDrain": keys(drain),
            "DrainBlocker": keys(blocker),
            "DaemonDrainEvent": keys(DaemonDrainEvent(drain: drain)),
        ]
    }
}
