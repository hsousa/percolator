import Foundation
@testable import PercolatorProtocol

/// Version 91's message field pins (#433): 90's plus `Device.kind`.
extension WireSurfaceTests {
    static let messageFieldSurfaces91: [String: [String]] = messageFieldSurfaces90.merging([
        "Device": ["addedAt", "connected", "id", "isCurrent", "kind", "lastSeen", "name", "publicKey"],
    ]) { _, added in added }

    /// The keys of 91's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields91() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let device = Device(
            id: "d-1", name: "n", publicKey: "k", addedAt: Date(timeIntervalSince1970: 0), lastSeen: Date(timeIntervalSince1970: 1),
            connected: true, isCurrent: true, kind: .ios)
        return try ["Device": keys(device)]
    }
}
