import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #874: the project settings row for `sessions.defaultWorkspace`.
@Suite(.timeLimit(.minutes(1))) struct DefaultWorkspaceSettingTests {
    static let id = ProjectID(host: HostID(rawValue: "h"), local: "p")

    func project(_ entry: ProjectSettingEntry?, git: Bool = true) -> Project {
        var project = Project(id: Self.id, name: "P", path: "/p", isGitRepository: git)
        var settings = ProjectSettings(sharedAvailable: git)
        if let entry { settings.entries[.defaultWorkspace] = entry }
        project.settings = settings
        return project
    }

    @Test func showsWhatAppliesAndTheBuiltInWithoutAnEntry() {
        #expect(DefaultWorkspaceSetting(project: project(nil)).choice == .worktree)
        #expect(DefaultWorkspaceSetting(project: project(.init(inherited: .string("root")))).choice == .root)
        #expect(DefaultWorkspaceSetting(project: project(.init(user: .string("worktree"), shared: .string("root")))).choice == .worktree)
        // An unknown word (a newer daemon's) reads as the built-in.
        #expect(DefaultWorkspaceSetting(project: project(.init(user: .string("cloud")))).choice == .worktree)
        #expect(DefaultWorkspaceSetting.choices.map(\.title) == ["Worktree", "Project Folder"])
    }

    @Test func picksWriteTheUserLayer() {
        let inherited = DefaultWorkspaceSetting(project: project(.init(inherited: .string("worktree"))))
        #expect(inherited.write(.root) == SettingWrite(key: .defaultWorkspace, user: .set(.string("root"))))
        // Already what applies: nothing to send.
        #expect(inherited.write(.worktree) == nil)
        // Back to the inherited value with nothing Shared removes the User value.
        let user = DefaultWorkspaceSetting(project: project(.init(user: .string("root"), inherited: .string("worktree"))))
        #expect(user.write(.worktree) == SettingWrite(key: .defaultWorkspace, user: .remove))
        // Back to Shared's value removes the override.
        let override = DefaultWorkspaceSetting(project: project(.init(user: .string("worktree"), shared: .string("root"))))
        #expect(override.write(.root) == SettingWrite(key: .defaultWorkspace, user: .remove))
        // Away from Shared makes an override.
        let shared = DefaultWorkspaceSetting(project: project(.init(shared: .string("root"), inherited: .string("worktree"))))
        #expect(shared.write(.worktree) == SettingWrite(key: .defaultWorkspace, user: .set(.string("worktree"))))
    }
}
