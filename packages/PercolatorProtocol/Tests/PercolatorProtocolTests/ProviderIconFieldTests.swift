import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct ProviderIconFieldTests {
    private func decode(_ json: String) throws -> ProviderInfo {
        try JSONDecoder().decode(ProviderInfo.self, from: Data(json.utf8))
    }

    @Test func iconRoundTrips() throws {
        let info = ProviderInfo(id: .claude, displayName: "Claude", available: true, icon: "claude")
        let data = try PercolatorJSON.encoder().encode(info)
        #expect(try JSONDecoder().decode(ProviderInfo.self, from: data).icon == "claude")
    }

    @Test func missingIconIsNil() throws {
        #expect(try decode(#"{"id":"claude"}"#).icon == nil)
    }

    @Test(arguments: [#"{"id":"x","icon":7}"#, #"{"id":"x","icon":null}"#, #"{"id":"x","icon":""}"#, #"{"id":"x","icon":["a"]}"#])
    func wrongTypeOrEmptyIconIsNilNotAFailedDecode(json: String) throws {
        let info = try decode(json)
        #expect(info.icon == nil)
        #expect(info.id == ProviderID("x"))
    }
}
