import Foundation
import Testing
@testable import PercolatorProtocol

/// `browser.publicSites` (138, #962).
@Suite(.timeLimit(.minutes(1))) struct BrowserPublicSitesWireTests {
    private func decode(_ text: String) throws -> HostSettings {
        try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(text.utf8))
    }

    @Test func theSettingRoundTripsAndReadsMalformedAsNil() throws {
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, browserPublicSites: .ask)
        let text = String(decoding: try PercolatorJSON.encoder().encode(settings), as: UTF8.self)
        #expect(text.contains(#""browserPublicSites":"ask""#))
        #expect(try decode(text).browserPublicSites == .ask)
        for bad in [#""later""#, "true", "null"] {
            #expect(try decode(text.replacingOccurrences(of: #""ask""#, with: bad)).browserPublicSites == nil)
        }
        #expect(try decode("{}").browserPublicSites == nil)
        #expect(HostSettingKey.browserPublicSites == "browser.publicSites")
        #expect(BrowserPublicSites.allCases.map(\.rawValue) == ["ask", "allow"])
    }
}
