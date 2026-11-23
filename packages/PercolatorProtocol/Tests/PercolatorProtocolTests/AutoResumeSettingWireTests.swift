import Foundation
import Testing
@testable import PercolatorProtocol

/// 125 (#912): `agent.autoResumeOnLimit` as project and host setting.
@Suite(.timeLimit(.minutes(1))) struct AutoResumeSettingWireTests {
    @Test func theProjectKeyIsGitOnlyAndNeverInTheFallbackLayer() {
        #expect(ProjectSettingKey.autoResumeOnLimit.rawValue == "agent.autoResumeOnLimit")
        var user = ProjectUserSettings()
        user[.autoResumeOnLimit] = .bool(true)
        #expect(user.isEmpty && user[.autoResumeOnLimit] == nil)
        #expect(ProjectSettingKey.autoResumeOnLimit.isGitOnly)
    }

    @Test func hostSettingsCarryItAndOlderOrMalformedPayloadsDecodeNil() throws {
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, autoResumeOnLimit: true)
        let json = try #require(String(data: PercolatorJSON.encoder().encode(settings), encoding: .utf8))
        #expect(json.contains(#""autoResumeOnLimit":true"#))
        #expect(try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(json.utf8)) == settings)
        let old = try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(#"{"xcslotShims":true}"#.utf8))
        #expect(old.autoResumeOnLimit == nil)
        let bad = try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(#"{"xcslotShims":true,"autoResumeOnLimit":"x"}"#.utf8))
        #expect(bad.autoResumeOnLimit == nil)
    }

    @Test func theHostKeyIsTheConfigKey() {
        #expect(HostSettingKey.autoResumeOnLimit == "agent.autoResumeOnLimit")
    }
}
