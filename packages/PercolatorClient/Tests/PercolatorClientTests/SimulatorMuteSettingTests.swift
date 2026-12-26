import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1612: what the mute row shows and writes.
@Suite(.timeLimit(.minutes(1))) struct SimulatorMuteSettingTests {
    private static func project(_ entry: ProjectSettingEntry?) -> Project {
        var project = Project(id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "p", path: "/p", isGitRepository: true)
        var settings = ProjectSettings(sharedAvailable: true)
        if let entry { settings.entries[.muteSimulatorsDuringTests] = entry }
        project.settings = settings
        return project
    }

    private static func host(_ on: Bool?) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, simulatorsMuteDuringTests: on)
    }

    @Test func aHostThatDoesNotKnowItHidesTheRow() {
        #expect(SimulatorMuteSetting(host: nil).isOn == nil)
        #expect(SimulatorMuteSetting(host: Self.host(nil)).isOn == nil)
        #expect(SimulatorMuteSetting(project: nil).isOn == nil)
        #expect(SimulatorMuteSetting(project: Self.project(nil)).isOn == nil)
        #expect(SimulatorMuteSetting(host: Self.host(false)).isOn == false)
    }

    @Test func theProjectsOwnValueWinsOverTheHosts() {
        #expect(SimulatorMuteSetting(project: Self.project(.init(inherited: .bool(true)))).isOn == true)
        #expect(SimulatorMuteSetting(project: Self.project(.init(user: .bool(false), inherited: .bool(true)))).isOn == false)
    }

    @Test func anEditGoesToTheUserLayerAndBackToWhatAppliesRemovesIt() {
        let inherited = SimulatorMuteSetting(project: Self.project(.init(inherited: .bool(true))))
        #expect(inherited.write(false) == SettingWrite(key: .muteSimulatorsDuringTests, user: .set(.bool(false))))
        #expect(inherited.write(true) == nil)
        let user = SimulatorMuteSetting(project: Self.project(.init(user: .bool(false), inherited: .bool(true))))
        #expect(user.write(true) == SettingWrite(key: .muteSimulatorsDuringTests, user: .remove))
    }
}
