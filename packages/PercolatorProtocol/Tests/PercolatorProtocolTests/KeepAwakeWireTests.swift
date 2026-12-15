import Foundation
import Testing
@testable import PercolatorProtocol

/// `HostSettings.keepAwake` and `host.keepAwake` (200, #714).
@Suite(.timeLimit(.minutes(1))) struct KeepAwakeWireTests {
    private func decode(_ text: String) throws -> HostSettings {
        try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(text.utf8))
    }

    private func text(_ settings: HostSettings) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(settings), as: UTF8.self)
    }

    @Test func trueAndFalseEncodeTheKeyAndRoundTrip() throws {
        for value in [true, false] {
            let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, keepAwake: value)
            let json = try text(settings)
            #expect(json.contains(#""keepAwake":\#(value)"#))
            #expect(try decode(json).keepAwake == value)
        }
    }

    @Test func nilOmitsTheKey() throws {
        let json = try text(HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true))
        #expect(!json.contains("keepAwake"))
        #expect(try decode(json).keepAwake == nil)
        #expect(try decode(#"{"autoName":{"enabled":true,"model":[]},"xcslotShims":true}"#).keepAwake == nil)
    }

    @Test func aMalformedValueReadsAsNilWithoutFailingTheSettings() throws {
        let base = try text(HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, keepAwake: true))
        for bad in ["7", #""yes""#, "null", "[]", "{}"] {
            let settings = try decode(base.replacingOccurrences(of: #""keepAwake":true"#, with: #""keepAwake":\#(bad)"#))
            #expect(settings.keepAwake == nil)
            #expect(settings.xcslotShims)
        }
        #expect(HostSettingKey.keepAwake == "host.keepAwake")
    }
}
