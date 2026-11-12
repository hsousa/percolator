import Foundation
@testable import PercolatorProtocol

/// Version 95's message field pins (#561): 94's plus `Welcome` (first pinned here) with `unverified`.
extension WireSurfaceTests {
    static let messageFieldSurfaces95: [String: [String]] = messageFieldSurfaces94.merging([
        "Welcome": ["daemonVersion", "epoch", "hostID", "protocolVersion", "routes", "seq", "snapshot", "unverified"],
    ]) { _, added in added }

    /// The keys of 95's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields95() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try ["Welcome": keys(Welcome(
            protocolVersion: 95, daemonVersion: "1", hostID: HostID(rawValue: "h"), snapshot: Snapshot(projects: [], sessions: []), seq: 1,
            epoch: "e", routes: ["ws://a"], unverified: true
        ))]
    }
}
