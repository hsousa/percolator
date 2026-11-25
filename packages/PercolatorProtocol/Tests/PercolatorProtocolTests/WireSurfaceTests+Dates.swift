import Foundation
import Testing
@testable import PercolatorProtocol

/// Date encoding pins (kept out of the main struct for its body length).
extension WireSurfaceTests {
    /// How `PercolatorJSON` encodes `Date(timeIntervalSince1970: 0.25)`; pinned from version 57 (earlier versions wrote
    /// whole seconds, not recorded). A format change bumps the version.
    static let dateEncodings: [Int: String] = Dictionary(uniqueKeysWithValues: (57...138).map { ($0, "1970-01-01T00:00:00.250Z") })

    @Test func currentVersionMatchesItsPinnedDateEncoding() throws {
        let data = try PercolatorJSON.encoder().encode([Date(timeIntervalSince1970: 0.25)])
        let encoded = try JSONSerialization.jsonObject(with: data) as? [String]
        let pinned = try #require(Self.dateEncodings[ProtocolVersion.current])
        #expect(encoded == [pinned])
    }
}
