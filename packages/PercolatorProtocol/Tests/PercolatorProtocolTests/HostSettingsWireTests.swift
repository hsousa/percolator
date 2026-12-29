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

    @Test func simIdleShutdownGolden() throws {
        #expect(HostSettingKey.xcslotSimIdleShutdownMinutes == "xcslot.simIdleShutdownMinutes")
        let settings = HostSettings(
            autoName: HostSettings.AutoName(enabled: false, model: []), xcslotShims: true, xcslotSimIdleShutdownMinutes: 0)
        let text = String(decoding: try PercolatorJSON.encoder().encode(settings), as: UTF8.self)
        #expect(text.contains(#""xcslotSimIdleShutdownMinutes":0"#))
        #expect(try decode(HostSettings.self, text) == settings)
    }

    @Test func simBootCapGolden() throws {
        #expect(HostSettingKey.xcslotSimBootCap == "xcslot.simBootCap")
        let settings = HostSettings(
            autoName: HostSettings.AutoName(enabled: false, model: []), xcslotShims: true, xcslotSimBootCap: 0, xcslotSimBootCapAuto: 3)
        let text = String(decoding: try PercolatorJSON.encoder().encode(settings), as: UTF8.self)
        #expect(text.contains(#""xcslotSimBootCap":0"#))
        #expect(text.contains(#""xcslotSimBootCapAuto":3"#))
        #expect(try decode(HostSettings.self, text) == settings)
        let plain = String(decoding: try PercolatorJSON.encoder().encode(HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true)), as: UTF8.self)
        #expect(!plain.contains("xcslotSimBootCap"))
    }

    /// #1675.
    @Test func browserMemoryLimitGolden() throws {
        #expect(HostSettingKey.browserMemoryLimitGB == "browser.memoryLimitGB")
        let settings = HostSettings(autoName: .init(enabled: false, model: []), xcslotShims: true, browserMemoryLimitGB: 0, browserMemoryLimitAutoGB: 8)
        let text = String(decoding: try PercolatorJSON.encoder().encode(settings), as: UTF8.self)
        #expect(text.contains(#""browserMemoryLimitGB":0"#) && text.contains(#""browserMemoryLimitAutoGB":8"#))
        #expect(try decode(HostSettings.self, text) == settings)
        let malformed = try decode(HostSettings.self, #"{"browserMemoryLimitGB":"4","browserMemoryLimitAutoGB":true}"#)
        #expect(malformed.browserMemoryLimitGB == nil && malformed.browserMemoryLimitAutoGB == nil)
    }

    @Test(arguments: [#"{"xcslotShims":true}"#, #"{"xcslotSimBootCap":"4","xcslotSimBootCapAuto":true}"#])
    func simBootCapMissingOrMalformedIsNil(_ text: String) throws {
        let settings = try decode(HostSettings.self, text)
        #expect(settings.xcslotSimBootCap == nil)
        #expect(settings.xcslotSimBootCapAuto == nil)
    }

    @Test(arguments: [#"{"xcslotShims":true}"#, #"{"xcslotSimIdleShutdownMinutes":"20"}"#])
    func simIdleShutdownMissingOrMalformedIsUnknown(_ text: String) throws {
        #expect(try decode(HostSettings.self, text).xcslotSimIdleShutdownMinutes == nil)
    }

    @Test func simIsolationGolden() throws {
        #expect(HostSettingKey.xcslotSimIsolation == "xcslot.simIsolation")
        let settings = HostSettings(autoName: HostSettings.AutoName(enabled: false, model: []), xcslotShims: true, xcslotSimIsolation: false)
        let text = try json(settings)
        #expect(text.contains(#""xcslotSimIsolation":false"#))
        #expect(try decode(HostSettings.self, text) == settings)
    }

    /// An older daemon (nil = on) and a malformed value.
    @Test(arguments: [#"{"xcslotShims":true}"#, #"{"xcslotSimIsolation":"no"}"#])
    func simIsolationMissingOrMalformedIsUnknown(_ text: String) throws {
        #expect(try decode(HostSettings.self, text).xcslotSimIsolation == nil)
    }

    @Test func budgetKeysName() {
        #expect(HostSettingKey.poolBudget("xcode") == "xcslot.pool.xcode.budget")
        #expect(HostSettingKey.pool(fromBudgetKey: "xcslot.pool.xcode.budget") == "xcode")
        #expect(HostSettingKey.pool(fromBudgetKey: "xcslot.pool..budget") == nil)
        #expect(HostSettingKey.pool(fromBudgetKey: "xcslot.shims") == nil)
    }

    @Test func agentDefaultKeysName() {
        #expect(HostSettingKey.agentDefault(.claude, .model) == "claude.model")
        #expect(HostSettingKey.agentDefault(.codex, .permissionMode) == "codex.permissionMode")
        #expect(HostSettingKey.agentDefault(fromKey: "codex.effort") == HostSettingKey.AgentDefault(provider: .codex, field: .effort))
        #expect(HostSettingKey.agentDefault(fromKey: "claude.binaryPath") == nil)
        #expect(HostSettingKey.agentDefault(fromKey: "gemini.model") == nil)
        #expect(HostSettingKey.agentDefault(fromKey: "model") == nil)
    }

    @Test func agentDefaultsGolden() throws {
        let settings = HostSettings(
            autoName: HostSettings.AutoName(enabled: true, model: ["apple"]), xcslotShims: true,
            agentDefaults: [.claude: AgentSettings(model: "opus", effort: "high")], cliDefaults: [.claude: AgentSettings(model: "sonnet")],
            legacyAgentDefaults: AgentSettings(permissionMode: "plan"))
        let text = try json(settings)
        #expect(text.contains(#""agentDefaults":{"claude":{"effort":"high","model":"opus"}}"#))
        #expect(text.contains(#""cliDefaults":{"claude":{"model":"sonnet"}}"#))
        #expect(text.contains(#""legacyAgentDefaults":{"permissionMode":"plan"}"#))
        #expect(try decode(HostSettings.self, text) == settings)
    }

    @Test func agentDefaultsFromAnOlderDaemonAreUnknown() throws {
        let settings = try decode(HostSettings.self, #"{"autoName":{"enabled":true,"model":[]},"xcslotShims":true}"#)
        #expect(settings.agentDefaults == nil)
        #expect(settings.cliDefaults == nil)
        #expect(settings.legacyAgentDefaults == nil)
    }

    @Test func malformedAgentDefaultsDecodeAsUnknown() throws {
        let text = #"{"agentDefaults":["claude"],"cliDefaults":{"claude":7},"legacyAgentDefaults":"x","xcslotShims":false}"#
        let settings = try decode(HostSettings.self, text)
        #expect(settings.agentDefaults == nil)
        #expect(settings.cliDefaults == nil)
        #expect(settings.legacyAgentDefaults == nil)
        #expect(settings.xcslotShims == false)
    }
}
