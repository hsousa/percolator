import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #874: `sessions.defaultWorkspace` as a project setting: its layered entry, `project.updateSetting` writes and
/// refusals, and the workspace a create without one makes.
@Suite(.timeLimit(.minutes(1))) struct DefaultWorkspaceSettingTests {
    func repoProject(_ f: ManagerFixture) async throws -> Project {
        try GitFixture.write(".percolator.local.json\n", to: ".gitignore", in: f.repo)
        try await GitFixture.commitAll("setup", in: f.repo)
        return try await f.manager.addProject(path: f.repo.path)
    }

    /// `sessions.defaultWorkspace` in the file, nil when absent.
    func value(in url: URL) -> String? {
        (ManagerFixture.json(url)?["sessions"] as? [String: Any])?["defaultWorkspace"] as? String
    }

    func createDefault(_ f: ManagerFixture, _ project: Project, _ name: String) async throws -> Session {
        try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: name, workspace: nil)).session
    }

    @Test func theEntryInheritsTheBuiltInWorktree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        let entry = try #require(project.settings?.entries[.defaultWorkspace])
        #expect(entry == ProjectSettingEntry(inherited: .string("worktree")))
        #expect(project.settings?.defaultWorkspace == .worktree)
    }

    @Test func theEntryInheritsTheGlobalLayer() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let text = try String(contentsOf: f.paths.configFile, encoding: .utf8)
        try text.replacingOccurrences(of: #"{"claude":"#, with: #"{"sessions": {"defaultWorkspace": "root"}, "claude":"#)
            .write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let project = try await repoProject(f)
        #expect(project.settings?[.defaultWorkspace].inherited == .string("root"))
        #expect(try await createDefault(f, project, "From global").workspace == .root)
    }

    @Test func eachLayerIsWrittenAndDecidesTheCreate() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        var updated = try await f.update(project, .defaultWorkspace, shared: .set(.string("root")))
        #expect(value(in: f.sharedFile) == "root")
        #expect(updated.settings?[.defaultWorkspace].shared == .string("root"))
        #expect(updated.settings?.defaultWorkspace == .root)
        #expect(try await createDefault(f, project, "Shared root").workspace == .root)

        updated = try await f.update(project, .defaultWorkspace, user: .set(.string("worktree")))
        #expect(value(in: f.localFile) == "worktree")
        #expect(updated.settings?.defaultWorkspace == .worktree)
        guard case .worktree = try await createDefault(f, project, "User worktree").workspace else {
            Issue.record("the User layer's worktree didn't win")
            return
        }

        updated = try await f.update(project, .defaultWorkspace, user: .remove, shared: .remove)
        #expect(value(in: f.localFile) == nil && value(in: f.sharedFile) == nil)
        #expect(updated.settings?[.defaultWorkspace] == ProjectSettingEntry(inherited: .string("worktree")))
        #expect(await f.store.project(project.id)?.userSettings == nil)
    }

    @Test func refusals() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        for value: ProjectSettingValue in [.string("folder"), .string("Root"), .string(""), .bool(true), .int(1)] {
            await #expect { try await f.update(project, .defaultWorkspace, user: .set(value)) } throws: {
                ($0 as? ProtocolError)?.code == .invalidRequest
            }
        }
        #expect(ManagerFixture.text(f.localFile) == nil)
    }

    @Test func aNonGitProjectHasNoEntryAndRefusesWrites() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plain = try await f.manager.addProject(path: folder.path)
        #expect(plain.settings?.entries[.defaultWorkspace] == nil)
        await #expect { try await f.update(plain, .defaultWorkspace, user: .set(.string("root"))) } throws: {
            ($0 as? ProtocolError)?.code == .invalidRequest
                && ($0 as? ProtocolError)?.message == "plain isn't a git repository, so its new sessions always use the project folder"
        }
        #expect(await f.store.project(plain.id)?.userSettings == nil)
    }

    @Test func everyGitOnlyKeyAndOnlyThoseHaveARefusal() {
        for key in ProjectSettingKey.allCases {
            #expect((SessionManager.gitOnlyRefusal(key, project: "p") != nil) == key.isGitOnly, "\(key)")
        }
        #expect(SessionManager.gitOnlyRefusal(.poolWipe, project: "p") == "p isn't a git repository, so it has no worktree pool")
    }

    @Test func theBuiltInIsWhatACreateWithNoLayerMakes() {
        #expect(ResolvedConfig.builtInDefaultWorkspace == .worktree)
        #expect(ResolvedConfig(PercolatorConfig()).defaultWorkspace == ResolvedConfig.builtInDefaultWorkspace)
    }
}
