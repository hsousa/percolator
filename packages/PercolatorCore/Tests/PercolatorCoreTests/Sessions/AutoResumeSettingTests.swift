import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #912: `agent.autoResumeOnLimit` as a project setting: inherited built-in, layered writes, refusals.
@Suite(.timeLimit(.minutes(1))) struct AutoResumeSettingTests {
    private func repoProject(_ f: ManagerFixture) async throws -> Project {
        try GitFixture.write(".percolator.local.json\n", to: ".gitignore", in: f.repo)
        try await GitFixture.commitAll("setup", in: f.repo)
        return try await f.manager.addProject(path: f.repo.path)
    }

    @Test func theEntryInheritsOffAndEachLayerOverridesIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        #expect(project.settings?[.autoResumeOnLimit] == ProjectSettingEntry(inherited: .bool(false)))
        var updated = try await f.update(project, .autoResumeOnLimit, shared: .set(.bool(true)))
        #expect(updated.settings?[.autoResumeOnLimit].effective == .bool(true))
        updated = try await f.update(project, .autoResumeOnLimit, user: .set(.bool(false)))
        #expect(updated.settings?[.autoResumeOnLimit].effective == .bool(false), "the project's own layer wins either way")
        let config = try #require(await f.manager.projectSettings.lastConfig(project.id))
        #expect(config.autoResumeOnLimit == false)
        updated = try await f.update(project, .autoResumeOnLimit, user: .remove, shared: .remove)
        #expect(updated.settings?[.autoResumeOnLimit] == ProjectSettingEntry(inherited: .bool(false)))
    }

    @Test func aNonBoolIsRefusedAndNothingIsWritten() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        for value: ProjectSettingValue in [.int(1), .string("true")] {
            await #expect { try await f.update(project, .autoResumeOnLimit, user: .set(value)) } throws: {
                ($0 as? ProtocolError)?.code == .invalidRequest
            }
        }
        #expect(ManagerFixture.text(f.localFile) == nil)
    }
}
