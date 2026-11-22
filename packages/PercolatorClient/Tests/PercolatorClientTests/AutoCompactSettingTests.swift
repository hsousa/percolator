import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #911: the compaction rows' project and host models.
@Suite(.timeLimit(.minutes(1))) struct AutoCompactSettingTests {
    static let id = ProjectID(host: HostID(rawValue: "h"), local: "p")

    func project(tokens: ProjectSettingEntry? = nil, idle: ProjectSettingEntry? = nil) -> Project {
        var project = Project(id: Self.id, name: "P", path: "/p", isGitRepository: true)
        var settings = ProjectSettings(sharedAvailable: true)
        if let tokens { settings.entries[.autoCompactAfter] = tokens }
        if let idle { settings.entries[.idleCompaction] = idle }
        project.settings = settings
        return project
    }

    @Test func showsWhatAppliesAndTheBuiltInsWithoutEntries() {
        let none = AutoCompactSetting(project: project())
        #expect(none.tokens == 400_000 && none.idleCompaction)
        let set = AutoCompactSetting(project: project(
            tokens: .init(user: .int(0), shared: .int(600_000), inherited: .int(400_000)), idle: .init(shared: .bool(false))))
        #expect(set.tokens == 0 && !set.idleCompaction)
        let host = AutoCompactSetting(host: HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, autoCompactAfter: 250_000, idleCompaction: false))
        #expect(host.tokens == 250_000 && !host.idleCompaction)
        let old = AutoCompactSetting(host: nil)
        #expect(old.tokens == 400_000 && old.idleCompaction)
    }

    @Test func theOptionsAreThePresetsPlusAnOddAppliedValue() {
        #expect(AutoCompactSetting(project: project()).options.map(\.title) == ["Off", "200k", "400k", "600k", "800k", "1M"])
        let odd = AutoCompactSetting(project: project(tokens: .init(user: .int(350_000), inherited: .int(400_000))))
        #expect(odd.options.map(\.tokens) == [0, 200_000, 350_000, 400_000, 600_000, 800_000, 1_000_000])
    }

    @Test func picksWriteTheUserLayerAndSkipNoOps() {
        let inherited = AutoCompactSetting(project: project(tokens: .init(inherited: .int(400_000)), idle: .init(inherited: .bool(true))))
        #expect(inherited.write(tokens: 0) == SettingWrite(key: .autoCompactAfter, user: .set(.int(0))))
        #expect(inherited.write(tokens: 400_000) == nil)
        #expect(inherited.write(tokens: 50_000) == nil, "outside the range: never sent")
        #expect(inherited.write(idleCompaction: false) == SettingWrite(key: .idleCompaction, user: .set(.bool(false))))
        #expect(inherited.write(idleCompaction: true) == nil)
        let user = AutoCompactSetting(project: project(tokens: .init(user: .int(0), inherited: .int(400_000))))
        #expect(user.write(tokens: 400_000) == SettingWrite(key: .autoCompactAfter, user: .remove))
    }
}
