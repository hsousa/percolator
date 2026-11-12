import Foundation
@testable import PercolatorProtocol

/// Version 93's message field pins (#515, ADR 0007): 92's plus `ConnectionNonce`.
extension WireSurfaceTests {
    static let messageFieldSurfaces93: [String: [String]] = messageFieldSurfaces91.merging([
        "ConnectionNonce": ["nonce"],
    ]) { _, added in added }

    /// The keys of 93's new types (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields93() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try ["ConnectionNonce": keys(ConnectionNonce(nonce: String(repeating: "a", count: PersonTicket.hexLength)))]
    }
}
