import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1399: the auto-resume row's project and host models, and what the limit banner reads.
@Suite(.timeLimit(.minutes(1))) struct LimitResumeSettingTests {
    static let id = ProjectID(host: HostID(rawValue: "h"), local: "p")

    static func project(_ entry: ProjectSettingEntry? = nil) -> Project {
        var project = Project(id: id, name: "P", path: "/p", isGitRepository: true)
        var settings = ProjectSettings(sharedAvailable: true)
        if let entry { settings.entries[.autoResumeOnLimit] = entry }
        project.settings = settings
        return project
    }

    static func host(_ on: Bool?) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, autoResumeOnLimit: on)
    }

    @Test func offUnlessSomethingTurnsItOn() {
        #expect(!LimitResumeSetting(project: Self.project()).isOn)
        #expect(!LimitResumeSetting(project: nil).isOn)
        #expect(!LimitResumeSetting(host: nil).isOn)
        #expect(LimitResumeSetting(host: Self.host(true)).isOn)
        #expect(LimitResumeSetting(project: Self.project(.init(inherited: .bool(true)))).isOn)
        #expect(!LimitResumeSetting(project: Self.project(.init(user: .bool(false), inherited: .bool(true)))).isOn)
    }

    @Test func theProjectOverridesTheHost() {
        #expect(!LimitResumeSetting.applies(project: nil, host: nil))
        #expect(LimitResumeSetting.applies(project: nil, host: Self.host(true)))
        // A project without settings (not a git project) follows the host.
        var plain = Self.project()
        plain.settings = nil
        #expect(LimitResumeSetting.applies(project: plain, host: Self.host(true)))
        #expect(!LimitResumeSetting.applies(project: Self.project(.init(user: .bool(false), inherited: .bool(true))), host: Self.host(true)))
        #expect(LimitResumeSetting.applies(project: Self.project(.init(shared: .bool(true), inherited: .bool(false))), host: Self.host(false)))
    }

    @Test func theToggleWritesTheUserLayerAndSkipsNoOps() {
        let inherited = LimitResumeSetting(project: Self.project(.init(inherited: .bool(false))))
        #expect(inherited.write(true) == SettingWrite(key: .autoResumeOnLimit, user: .set(.bool(true))))
        #expect(inherited.write(false) == nil)
        let user = LimitResumeSetting(project: Self.project(.init(user: .bool(true), inherited: .bool(false))))
        #expect(user.write(false) == SettingWrite(key: .autoResumeOnLimit, user: .remove))
    }
}
