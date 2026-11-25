import Foundation
@testable import PercolatorProtocol

/// Version 140's message field pins (#969): 139's plus `Welcome.lanSubnets`.
extension WireSurfaceTests {
    static let messageFieldSurfaces140: [String: [String]] = messageFieldSurfaces139.merging([
        "Welcome": ["daemonVersion", "epoch", "hostID", "lanSubnets", "protocolVersion", "routes", "seq", "snapshot", "unverified"],
    ]) { _, added in added }

    /// The keys of 140's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields140() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try ["Welcome": keys(Welcome(
            protocolVersion: 140, daemonVersion: "1", hostID: HostID(rawValue: "h"), snapshot: Snapshot(projects: [], sessions: []), seq: 1,
            epoch: "e", routes: ["ws://a"], unverified: true, lanSubnets: ["10.0.0.0/24"]
        ))]
    }
}
