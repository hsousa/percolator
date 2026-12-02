import Foundation
import Testing
@testable import PercolatorProtocol

/// 161 (#1127): `client.activity` and the push away settings.
@Suite(.timeLimit(.minutes(1))) struct ClientActivityWireTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(text.utf8))
    }

    @Test func requestGolden() throws {
        let params = ClientActivityParams(state: .idle, idleSeconds: 45, notificationsAllowed: false)
        let envelope = Envelope.request(id: 1, .clientActivity(params))
        let text = try json(envelope)
        #expect(text == #"{"id":1,"method":"client.activity","params":{"idleSeconds":45,"notificationsAllowed":false,"state":"idle"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func optionalsAreOmitted() throws {
        #expect(try json(ClientActivityParams(state: .active)) == #"{"state":"active"}"#)
        #expect(try json(ClientActivityParams(state: .locked)) == #"{"state":"locked"}"#)
    }

    @Test func malformedOptionalsReadNil() throws {
        let params = try decode(ClientActivityParams.self, #"{"state":"locked","idleSeconds":"5","notificationsAllowed":"no"}"#)
        #expect(params == ClientActivityParams(state: .locked))
        #expect(try decode(ClientActivityParams.self, #"{"state":"idle","idleSeconds":-3}"#).idleSeconds == nil)
    }

    @Test(arguments: [#"{}"#, #"{"state":"asleep"}"#, #"{"state":3}"#])
    func anUnknownOrMissingStateFailsTheRequest(_ text: String) {
        #expect(throws: (any Error).self) { try decode(ClientActivityParams.self, text) }
    }

    /// 168 (#1196): a phone going to the background reports `background`.
    @Test func statesIncludeBackground() throws {
        #expect(ClientActivityState.allCases.map(\.rawValue) == ["active", "idle", "locked", "background"])
        #expect(try decode(ClientActivityParams.self, #"{"state":"background"}"#).state.rawValue == "background")
    }

    @Test func timings() {
        #expect(ClientActivityRules.idleAfter == .seconds(30))
        #expect(ClientActivityRules.refreshEvery == .seconds(60))
        #expect(ClientActivityRules.activeStaleAfter == .seconds(150))
    }

    @Test func pushSettingsKeysAndFields() throws {
        #expect(HostSettingKey.pushAwayAfterMinutes == "push.awayAfterMinutes")
        #expect(HostSettingKey.pushLockCountsAsAway == "push.lockCountsAsAway")
        #expect(PushAwayRules.defaultMinutes == 2)
        #expect(PushAwayRules.minutesRange == 1...60)
        var settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true)
        settings.pushAwayAfterMinutes = 5
        settings.pushLockCountsAsAway = false
        let text = try json(settings)
        #expect(text.contains(#""pushAwayAfterMinutes":5"#))
        #expect(text.contains(#""pushLockCountsAsAway":false"#))
        let decoded = try decode(HostSettings.self, text)
        #expect(decoded.pushAwayAfterMinutes == 5)
        #expect(decoded.pushLockCountsAsAway == false)
    }

    @Test(arguments: [#"{"xcslotShims":true}"#, #"{"pushAwayAfterMinutes":"2","pushLockCountsAsAway":1}"#])
    func pushSettingsMissingOrMalformedAreUnknown(_ text: String) throws {
        let settings = try decode(HostSettings.self, text)
        #expect(settings.pushAwayAfterMinutes == nil)
        #expect(settings.pushLockCountsAsAway == nil)
    }
}
