import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A session's agents launch with its own workspace's Claude project files, so its trust is judged there too: the status
/// a session is shown and the approval it gives are that workspace's, whatever the project root holds (#1271).
@Suite(.timeLimit(.minutes(1))) struct WorkspaceClaudeTrustTests {
    static let settings = ".claude/settings.json"
    static let branchText = #"{"permissions": {"allow": ["Bash(ls)"]}}"#
    static let rootText = #"{"hooks": {}}"#
    static let command = #"{"terminals": [{"name": "build", "command": "make"}]}"#

    struct Rig {
        let f: ManagerFixture
        let project: Project
        let session: Session
        let worktree: URL

        func write(_ text: String, _ file: String, in root: URL) throws {
            let url = root.appending(path: file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        func status(session: Bool) async throws -> ProjectTrustStatus {
            try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id, sessionID: session ? self.session.id : nil))
        }

        @discardableResult
        func approve(session: Bool) async throws -> Project {
            let shown = try await status(session: session)
            return try await f.manager.setProjectTrust(
                SetTrustParams(projectID: project.id, hash: shown.hash, sessionID: session ? self.session.id : nil))
        }

        var stored: Project {
            get async throws { try #require(await f.store.project(project.id)) }
        }

        /// What a launch in `workspace` passes for the project's Claude files.
        func launchFlag(in workspace: URL) async throws -> [String] {
            let config = await ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()).config(for: try await stored)
            return ClaudeLaunch.settingSourcesArguments(config: config, workspace: workspace)
        }

        /// The project's terminal command applies (the shared gate is honoured).
        func commandApplies() async throws -> Bool {
            let config = await ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()).config(for: try await stored)
            return config.terminals.contains { $0.name == "build" }
        }
    }

    static func rig(rootFiles: [String: String] = [:]) async throws -> Rig {
        let f = try await ManagerFixture.make()
        for (file, text) in rootFiles {
            let url = f.repo.appending(path: file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return Rig(f: f, project: project, session: session, worktree: URL(fileURLWithPath: path, isDirectory: true))
    }

    static let flag = ["--setting-sources", "user"]

    /// The reported case: the root checkout has no Claude files (it is behind), the worktree has one. The root's status
    /// had nothing to review while every launch in the worktree dropped the project's settings.
    @Test func aWorktreeFileTheRootLacksIsShownAndApprovableOnTheSession() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        try rig.write(Self.branchText, Self.settings, in: rig.worktree)
        #expect(try await rig.status(session: false).state == .noCommands)
        let shown = try await rig.status(session: true)
        #expect(shown.state == .untrusted)
        #expect(shown.items.map(\.file) == [Self.settings])
        #expect(try await rig.launchFlag(in: rig.worktree) == Self.flag)

        try await rig.approve(session: true)
        #expect(try await rig.status(session: true).state == .trusted)
        #expect(try await rig.stored.trustedClaudeFiles == shown.items)
        #expect(try await rig.launchFlag(in: rig.worktree).isEmpty)
        #expect(try await rig.launchFlag(in: rig.f.repo).isEmpty)
    }

    /// The root's commands and its Claude file approved; a worktree with another Claude file shows `changed` on the
    /// session only, and approving it there never stops the root's commands.
    @Test func approvingAWorktreesFileKeepsTheRootsCommands() async throws {
        let rig = try await Self.rig(rootFiles: [".percolator.json": Self.command, Self.settings: Self.rootText])
        defer { rig.f.temp.remove() }
        try await rig.approve(session: false)
        #expect(try await rig.commandApplies())
        try rig.write(Self.branchText, Self.settings, in: rig.worktree)
        #expect(try await rig.status(session: false).state == .trusted)
        #expect(try await rig.status(session: true).state == .changed)
        #expect(try await rig.launchFlag(in: rig.worktree) == Self.flag)

        try await rig.approve(session: true)
        #expect(try await rig.commandApplies())
        #expect(try await rig.launchFlag(in: rig.worktree).isEmpty)
        // The root's other version is now the unapproved one: shown there, and only its launch drops the files.
        #expect(try await rig.status(session: false).state == .changed)
        #expect(try await rig.launchFlag(in: rig.f.repo) == Self.flag)
        #expect(try await rig.commandApplies())
    }

    @Test func aWorktreeFileChangedOrRemovedIsJudgedAgain() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        try rig.write(Self.branchText, Self.settings, in: rig.worktree)
        try await rig.approve(session: true)
        try rig.write(Self.rootText, Self.settings, in: rig.worktree)
        #expect(try await rig.status(session: true).state == .changed)
        #expect(try await rig.launchFlag(in: rig.worktree) == Self.flag)
        try FileManager.default.removeItem(at: rig.worktree.appending(path: Self.settings))
        #expect(try await rig.status(session: true).state == .noCommands)
        #expect(try await rig.launchFlag(in: rig.worktree).isEmpty)
    }

    /// Approving a checkout without Claude files (only commands) leaves the files another checkout's review approved.
    @Test func anApprovalWithoutClaudeFilesKeepsTheApprovedOnes() async throws {
        let rig = try await Self.rig(rootFiles: [".percolator.json": Self.command])
        defer { rig.f.temp.remove() }
        try rig.write(Self.branchText, Self.settings, in: rig.worktree)
        try await rig.approve(session: true)
        let approved = try await rig.stored.trustedClaudeFiles
        #expect(approved != nil)
        try rig.write(#"{"terminals": [{"name": "build", "command": "make all"}]}"#, ".percolator.json", in: rig.f.repo)
        #expect(try await rig.status(session: false).state == .changed)
        try await rig.approve(session: false)
        #expect(try await rig.stored.trustedClaudeFiles == approved)
        #expect(try await rig.launchFlag(in: rig.worktree).isEmpty)
    }

    @Test func revokingForgetsTheClaudeFiles() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        try rig.write(Self.branchText, Self.settings, in: rig.worktree)
        try await rig.approve(session: true)
        _ = try await rig.f.manager.setProjectTrust(SetTrustParams(projectID: rig.project.id, hash: nil))
        #expect(try await rig.stored.trustedClaudeFiles == nil)
        #expect(try await rig.status(session: true).state == .untrusted)
        #expect(try await rig.launchFlag(in: rig.worktree) == Self.flag)
    }

    /// An approval names the hash the session was shown: the root's hash (another file set) is refused for it.
    @Test func anApprovalIsCheckedAgainstTheShownWorkspace() async throws {
        let rig = try await Self.rig(rootFiles: [Self.settings: Self.rootText])
        defer { rig.f.temp.remove() }
        try rig.write(Self.branchText, Self.settings, in: rig.worktree)
        let rootHash = try await rig.status(session: false).hash
        await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.setProjectTrust(SetTrustParams(projectID: rig.project.id, hash: rootHash, sessionID: rig.session.id))
        }
        #expect(try await rig.stored.trustedClaudeFiles == nil)
    }

    @Test func aSessionOfAnotherProjectOrNoneIsRefused() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let other = try await GitFixture.makeRepository(in: rig.f.temp.url, name: "other")
        let otherProject = try await rig.f.manager.addProject(path: other.path)
        let target = ProjectTrustTarget(projectID: otherProject.id, sessionID: rig.session.id)
        await #expect(throws: ProtocolError.self) { try await rig.f.manager.projectTrust(target) }
        let missing = ProjectTrustTarget(projectID: rig.project.id, sessionID: SessionID(host: ManagerFixture.host, local: "gone"))
        do {
            _ = try await rig.f.manager.projectTrust(missing)
            Issue.record("a missing session answered")
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
        await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.projectTrustFile(TrustFileParams(projectID: otherProject.id, file: Self.settings, sessionID: rig.session.id))
        }
    }

    /// A review of the session's file shows the worktree's text, and once approved there, that version as approved.
    @Test func theReviewReadsTheWorkspacesFile() async throws {
        let rig = try await Self.rig(rootFiles: [Self.settings: Self.rootText])
        defer { rig.f.temp.remove() }
        try rig.write(Self.branchText, Self.settings, in: rig.worktree)
        let params = TrustFileParams(projectID: rig.project.id, file: Self.settings, sessionID: rig.session.id)
        let before = try await rig.f.manager.projectTrustFile(params)
        #expect(before.current.text == Self.branchText && before.approved == nil)
        try await rig.approve(session: true)
        let after = try await rig.f.manager.projectTrustFile(params)
        #expect(after.approved?.text == Self.branchText)
        let root = try await rig.f.manager.projectTrustFile(TrustFileParams(projectID: rig.project.id, file: Self.settings))
        #expect(root.current.text == Self.rootText && root.approved?.text == Self.branchText)
    }

    /// Before #1271 the root's Claude files were inside the shared hash: a project still holding that combined hash keeps
    /// both approvals, its review copies included. One whose files changed since keeps nothing it didn't approve.
    @Test func aCombinedApprovalIsCarriedOverAtStart() async throws {
        let rig = try await Self.rig(rootFiles: [".percolator.json": Self.command, Self.settings: Self.rootText])
        defer { rig.f.temp.remove() }
        let trust = ConfigLoader(paths: rig.f.paths).loadWithTrust(repositoryRoot: rig.f.repo, approvedHash: nil).trust
        let combined = ConfigLoader.hash(of: trust.shared.items + trust.claude.items)
        let copies = TrustedFileCopies(
            project: rig.project.id, projectDirectory: rig.f.paths.projectDirectory(rig.project.id), database: rig.f.database)
        try copies.record(items: trust.claude.items, contents: [Self.settings: Data(Self.rootText.utf8)], trustHash: combined)
        _ = try await rig.f.store.updateProject(rig.project.id) { $0.trustedConfigHash = combined }

        await rig.f.manager.migrateClaudeTrust()
        let stored = try await rig.stored
        #expect(stored.trustedConfigHash == trust.shared.hash)
        #expect(stored.trustedClaudeFiles == trust.claude.items)
        #expect(try await rig.status(session: false).state == .trusted)
        #expect(try await rig.commandApplies())
        let file = try await rig.f.manager.projectTrustFile(TrustFileParams(projectID: rig.project.id, file: Self.settings))
        #expect(file.approved?.text == Self.rootText)
    }

    @Test func aCombinedApprovalOfOtherFilesIsNotCarriedOver() async throws {
        let rig = try await Self.rig(rootFiles: [".percolator.json": Self.command, Self.settings: Self.rootText])
        defer { rig.f.temp.remove() }
        let trust = ConfigLoader(paths: rig.f.paths).loadWithTrust(repositoryRoot: rig.f.repo, approvedHash: nil).trust
        let combined = ConfigLoader.hash(of: trust.shared.items + trust.claude.items)
        _ = try await rig.f.store.updateProject(rig.project.id) { $0.trustedConfigHash = combined }
        try rig.write(Self.branchText, Self.settings, in: rig.f.repo)

        await rig.f.manager.migrateClaudeTrust()
        let stored = try await rig.stored
        #expect(stored.trustedConfigHash == combined && stored.trustedClaudeFiles == nil)
        #expect(try await rig.status(session: false).state == .changed)
        #expect(try await !rig.commandApplies())
    }

    /// A removed and re-added project gets its Claude approval back with the rest of its trust.
    @Test func aReAddedProjectKeepsItsClaudeApproval() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let url = f.repo.appending(path: Self.settings)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.rootText.write(to: url, atomically: true, encoding: .utf8)
        let project = try await f.manager.addProject(path: f.repo.path)
        let shown = try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id))
        _ = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: shown.hash))
        _ = try await f.manager.removeProject(project.id, removeWorktrees: false, force: true)
        let readded = try await f.manager.addProject(path: f.repo.path)
        #expect(try #require(await f.store.project(readded.id)).trustedClaudeFiles == shown.items)
        #expect(try await f.manager.projectTrust(ProjectTrustTarget(projectID: readded.id)).state == .trusted)
    }
}
