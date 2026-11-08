import Foundation
import Testing
@testable import PercolatorProtocol

/// `host.setSetting`, `Snapshot.hostSettings` and the `host.settings` event (65, #212).
@Suite(.timeLimit(.minutes(1))) struct HostSettingsWireTests {
    static let sample = HostSettings(
        autoName: HostSettings.AutoName(enabled: true, model: ["apple", "haiku"], instructions: "Be brief", references: ["(?<id>#\\d+)"]),
        xcslotShims: false, userShimsInstalled: true, appleModelAvailable: false
    )

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test(arguments: [HostSettingValue.bool(true), .int(4), .string("x"), .strings(["a", "b"]), .strings([]), .unset])
    func valueRoundTrips(_ value: HostSettingValue) throws {
        #expect(try decode(HostSettingValue.self, json(value)) == value)
    }

    @Test func valueWireShapes() throws {
        #expect(try json(HostSettingValue.bool(true)) == #"{"bool":true}"#)
        #expect(try json(HostSettingValue.int(4)) == #"{"int":4}"#)
        #expect(try json(HostSettingValue.string("x")) == #"{"string":"x"}"#)
        #expect(try json(HostSettingValue.strings(["a"])) == #"{"strings":["a"]}"#)
        #expect(try json(HostSettingValue.unset) == #"{"unset":true}"#)
    }

    @Test(arguments: [#"{}"#, #"{"bool":true,"int":1}"#, #"{"unset":false}"#, #"{"int":"4"}"#, #"{"bool":"yes"}"#, #"{"strings":"a"}"#, #"[1]"#])
    func malformedValuesFail(_ text: String) {
        #expect(throws: (any Error).self) { try decode(HostSettingValue.self, text) }
    }

    @Test func requestGolden() throws {
        let envelope = Envelope.request(id: 1, .hostSetSetting(HostSettingParams(key: "xcslot.shims", value: .bool(false))))
        let text = try json(envelope)
        #expect(text == #"{"id":1,"method":"host.setSetting","params":{"key":"xcslot.shims","value":{"bool":false}},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func eventRoundTrips() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 3, event: .hostSettingsUpdated(Self.sample)))
        let text = try json(envelope)
        #expect(text.contains(#""event":"host.settings""#))
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func settingsOmitUnknownStatus() throws {
        let settings = HostSettings(autoName: HostSettings.AutoName(enabled: false, model: ["haiku"]), xcslotShims: true)
        #expect(try json(settings) == #"{"autoName":{"enabled":false,"model":["haiku"],"references":[]},"xcslotShims":true}"#)
        #expect(try decode(HostSettings.self, json(settings)) == settings)
    }

    @Test func settingsDecodeTolerantly() throws {
        let settings = try decode(HostSettings.self, "{}")
        #expect(settings.autoName.enabled)
        #expect(settings.autoName.model.isEmpty)
        #expect(settings.xcslotShims)
        #expect(settings.userShimsInstalled == nil)
        #expect(settings.appleModelAvailable == nil)
    }

    @Test func snapshotWithoutHostSettingsDecodes() throws {
        let snapshot = try decode(Snapshot.self, #"{"projects":[],"sessions":[]}"#)
        #expect(snapshot.hostSettings == nil)
        let keys = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(snapshot)) as? [String: Any]
        #expect(keys?["hostSettings"] == nil)
    }

    @Test func snapshotWithMalformedHostSettingsDecodesWithout() throws {
        let snapshot = try decode(Snapshot.self, #"{"projects":[],"sessions":[],"hostSettings":{"autoName":7},"fullDiskAccess":true}"#)
        #expect(snapshot.hostSettings == nil)
        #expect(snapshot.fullDiskAccess == true)
    }

    @Test func snapshotCarriesHostSettings() throws {
        let snapshot = Snapshot(projects: [], sessions: [], hostSettings: Self.sample)
        #expect(try decode(Snapshot.self, json(snapshot)).hostSettings == Self.sample)
    }

    @Test func budgetKeysName() {
        #expect(HostSettingKey.poolBudget("xcode") == "xcslot.pool.xcode.budget")
        #expect(HostSettingKey.pool(fromBudgetKey: "xcslot.pool.xcode.budget") == "xcode")
        #expect(HostSettingKey.pool(fromBudgetKey: "xcslot.pool..budget") == nil)
        #expect(HostSettingKey.pool(fromBudgetKey: "xcslot.shims") == nil)
    }
}
