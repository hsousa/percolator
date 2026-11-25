import Foundation
import Testing
@testable import PercolatorProtocol

/// `host.name` (141, #974).
@Suite(.timeLimit(.minutes(1))) struct HostNameWireTests {
    private func decode(_ text: String) throws -> HostSettings {
        try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(text.utf8))
    }

    @Test func theNameRoundTripsAndReadsMalformedAsNil() throws {
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, name: "Studio")
        let text = String(decoding: try PercolatorJSON.encoder().encode(settings), as: UTF8.self)
        #expect(text.contains(#""name":"Studio""#))
        #expect(try decode(text).name == "Studio")
        for bad in ["7", "true", "null", "[]"] {
            #expect(try decode(text.replacingOccurrences(of: #""Studio""#, with: bad)).name == nil)
        }
        #expect(try decode("{}").name == nil)
        #expect(HostSettingKey.hostName == "host.name")
    }
}
