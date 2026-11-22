import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #911: `agent.autoCompactAfter` and `agent.idleCompaction` as project settings: layered entries, writes, refusals,
/// and the resolved config a write produces.
@Suite(.timeLimit(.minutes(1))) struct AutoCompactSettingTests {
    func repoProject(_ f: ManagerFixture) async throws -> Project {
        try GitFixture.write(".percolator.local.json\n", to: ".gitignore", in: f.repo)
        try await GitFixture.commitAll("setup", in: f.repo)
        return try await f.manager.addProject(path: f.repo.path)
    }

    func agentValue(in url: URL, _ key: String) -> Any? {
        (ManagerFixture.json(url)?["agent"] as? [String: Any])?[key]
    }

    @Test func theEntriesInheritTheBuiltIns() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        #expect(project.settings?[.autoCompactAfter] == ProjectSettingEntry(inherited: .int(400_000)))
        #expect(project.settings?[.idleCompaction] == ProjectSettingEntry(inherited: .bool(true)))
    }

    @Test func eachLayerIsWrittenAndTheUserLayerWins() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        var updated = try await f.update(project, .autoCompactAfter, shared: .set(.int(600_000)))
        #expect(agentValue(in: f.sharedFile, "autoCompactAfter") as? Int == 600_000)
        #expect(updated.settings?[.autoCompactAfter].effective == .int(600_000))
        updated = try await f.update(project, .autoCompactAfter, user: .set(.int(0)))
        #expect(agentValue(in: f.localFile, "autoCompactAfter") as? Int == 0)
        #expect(updated.settings?[.autoCompactAfter].effective == .int(0), "0 = off wins over the Shared value")
        updated = try await f.update(project, .idleCompaction, user: .set(.bool(false)))
        #expect(agentValue(in: f.localFile, "idleCompaction") as? Bool == false)
        #expect(updated.settings?[.idleCompaction].effective == .bool(false))
        let config = try #require(await f.manager.projectSettings.lastConfig(project.id))
        #expect(config.autoCompactAfter == 0 && config.idleCompaction == false)
        updated = try await f.update(project, .autoCompactAfter, user: .remove, shared: .remove)
        #expect(updated.settings?[.autoCompactAfter] == ProjectSettingEntry(inherited: .int(400_000)))
        #expect(agentValue(in: f.localFile, "autoCompactAfter") == nil)
    }

    @Test func refusals() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        let bad: [(ProjectSettingKey, ProjectSettingValue)] = [
            (.autoCompactAfter, .int(50_000)), (.autoCompactAfter, .int(1_000_001)), (.autoCompactAfter, .int(-1)),
            (.autoCompactAfter, .string("400000")), (.autoCompactAfter, .bool(true)), (.idleCompaction, .int(1)),
            (.idleCompaction, .string("true")),
        ]
        for (key, value) in bad {
            await #expect { try await f.update(project, key, user: .set(value)) } throws: {
                ($0 as? ProtocolError)?.code == .invalidRequest
            }
        }
        #expect(ManagerFixture.text(f.localFile) == nil)
    }

    @Test func theRangeEdgesAreAccepted() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        for tokens in [100_000, 1_000_000, 0] {
            let updated = try await f.update(project, .autoCompactAfter, user: .set(.int(tokens)))
            #expect(updated.settings?[.autoCompactAfter].effective == .int(tokens))
        }
    }

    @Test func aHandEditedOutOfRangeValueShowsWhatTheDaemonApplies() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        try #"{"version": 1, "agent": {"autoCompactAfter": 5000}}"#.write(to: f.sharedFile, atomically: true, encoding: .utf8)
        await f.manager.configFilesChanged(project.id)
        let entry = try #require(await f.store.project(project.id)?.settings?[.autoCompactAfter])
        #expect(entry.shared == .int(100_000), "clamped like ResolvedConfig")
    }

    @Test func aNonGitProjectHasNoEntriesAndRefusesWrites() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plain = try await f.manager.addProject(path: folder.path)
        #expect(plain.settings?.entries[.autoCompactAfter] == nil && plain.settings?.entries[.idleCompaction] == nil)
        await #expect { try await f.update(plain, .autoCompactAfter, user: .set(.int(0))) } throws: {
            ($0 as? ProtocolError)?.code == .invalidRequest
        }
    }
}
