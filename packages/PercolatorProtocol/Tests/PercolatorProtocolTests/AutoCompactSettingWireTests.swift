import Foundation
import Testing
@testable import PercolatorProtocol

/// 121 (#911): `agent.autoCompactAfter|idleCompaction` as project and host settings.
@Suite(.timeLimit(.minutes(1))) struct AutoCompactSettingWireTests {
    @Test func theProjectKeysAreGitOnlyAndNeverInTheFallbackLayer() {
        #expect(ProjectSettingKey.autoCompactAfter.rawValue == "agent.autoCompactAfter")
        #expect(ProjectSettingKey.idleCompaction.rawValue == "agent.idleCompaction")
        var user = ProjectUserSettings()
        user[.autoCompactAfter] = .int(0)
        user[.idleCompaction] = .bool(false)
        #expect(user.isEmpty && user[.autoCompactAfter] == nil && user[.idleCompaction] == nil)
        #expect(ProjectSettingKey.autoCompactAfter.isGitOnly && ProjectSettingKey.idleCompaction.isGitOnly)
    }

    @Test func theRulesAcceptOffAndTheRangeOnly() {
        #expect(AutoCompactRules.isValid(0) && AutoCompactRules.isValid(100_000) && AutoCompactRules.isValid(1_000_000))
        #expect(!AutoCompactRules.isValid(-1) && !AutoCompactRules.isValid(99_999) && !AutoCompactRules.isValid(1_000_001))
        #expect(AutoCompactRules.builtInDefault == 400_000)
    }

    @Test func hostSettingsCarryTheTwoValuesAndOlderPayloadsDecodeNil() throws {
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, autoCompactAfter: 0, idleCompaction: false)
        let json = try #require(String(data: PercolatorJSON.encoder().encode(settings), encoding: .utf8))
        #expect(json.contains(#""autoCompactAfter":0"#) && json.contains(#""idleCompaction":false"#))
        #expect(try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(json.utf8)) == settings)
        let old = try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(#"{"xcslotShims":true}"#.utf8))
        #expect(old.autoCompactAfter == nil && old.idleCompaction == nil)
        let bad = try PercolatorJSON.decoder().decode(
            HostSettings.self, from: Data(#"{"xcslotShims":true,"autoCompactAfter":"x","idleCompaction":3}"#.utf8))
        #expect(bad.autoCompactAfter == nil && bad.idleCompaction == nil)
    }

    @Test func theHostKeysAreTheConfigKeys() {
        #expect(HostSettingKey.autoCompactAfter == "agent.autoCompactAfter")
        #expect(HostSettingKey.idleCompaction == "agent.idleCompaction")
    }
}
