import Foundation
@testable import PercolatorProtocol

/// Version 174's message field pins (#1259): 173's plus `Welcome.staleExecutable`.
extension WireSurfaceTests {
    static let messageFieldSurfaces174: [String: [String]] = messageFieldSurfaces173.merging([
        "Welcome": [
            "daemonVersion", "epoch", "hostID", "lanSubnets", "minimumPeer", "protocolVersion", "routes", "seq", "snapshot", "staleExecutable",
            "unverified",
        ],
    ]) { _, added in added }

    /// The keys of 174's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields174() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "Welcome": keys(Welcome(
                protocolVersion: 174, daemonVersion: "1", hostID: HostID(rawValue: "h"), snapshot: Snapshot(projects: [], sessions: []), seq: 1,
                epoch: "e", routes: ["ws://a"], unverified: true, lanSubnets: ["10.0.0.0/24"], minimumPeer: 160, staleExecutable: true)),
        ]
    }
}
