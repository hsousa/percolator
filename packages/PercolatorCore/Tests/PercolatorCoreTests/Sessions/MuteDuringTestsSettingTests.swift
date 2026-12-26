import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1612: `simulators.muteDuringTests` as a project setting: inherited built-in, layered writes, refusals.
@Suite(.timeLimit(.minutes(1))) struct MuteDuringTestsSettingTests {
    private func repoProject(_ f: ManagerFixture) async throws -> Project {
        try GitFixture.write(".percolator.local.json\n", to: ".gitignore", in: f.repo)
        try await GitFixture.commitAll("setup", in: f.repo)
        return try await f.manager.addProject(path: f.repo.path)
    }

    @Test func theEntryInheritsOnAndEachLayerOverridesIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        #expect(project.settings?[.muteSimulatorsDuringTests] == ProjectSettingEntry(inherited: .bool(true)))
        var updated = try await f.update(project, .muteSimulatorsDuringTests, shared: .set(.bool(false)))
        #expect(updated.settings?[.muteSimulatorsDuringTests].effective == .bool(false))
        updated = try await f.update(project, .muteSimulatorsDuringTests, user: .set(.bool(true)))
        #expect(updated.settings?[.muteSimulatorsDuringTests].effective == .bool(true), "the project's own layer wins either way")
        let config = try #require(await f.manager.projectSettings.lastConfig(project.id))
        #expect(config.simulatorsMuteDuringTests == true)
        updated = try await f.update(project, .muteSimulatorsDuringTests, user: .remove, shared: .remove)
        #expect(updated.settings?[.muteSimulatorsDuringTests] == ProjectSettingEntry(inherited: .bool(true)))
    }

    @Test func aNonBoolIsRefusedAndNothingIsWritten() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        for value: ProjectSettingValue in [.int(1), .string("true")] {
            await #expect { try await f.update(project, .muteSimulatorsDuringTests, user: .set(value)) } throws: {
                ($0 as? ProtocolError)?.code == .invalidRequest
            }
        }
        #expect(ManagerFixture.text(f.localFile) == nil)
    }
}
