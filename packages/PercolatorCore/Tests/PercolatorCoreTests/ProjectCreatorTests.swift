import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #368: creating projects, with real git reading a config of the test's own, never the developer's.
@Suite(.timeLimit(.minutes(1))) struct ProjectCreatorTests {
    private struct Rig {
        let f: ManagerFixture
        let creator: ProjectCreator
        let cloner: ProjectCloner
        var code: URL { f.temp.url.appending(path: "Code") }

        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: f.temp.url.appending(path: path).path) }
        func makeFolder(_ path: String) throws {
            try FileManager.default.createDirectory(at: f.temp.url.appending(path: path), withIntermediateDirectories: true)
        }
        func create(_ name: String, in parent: String = "Code", git: Bool = true, space: SpaceID? = nil) async throws -> Project {
            try await creator.create(name: name, parent: f.temp.url.appending(path: parent).path, git: git, space: space)
        }
        func refusal(_ name: String, in parent: String = "Code", git: Bool = true) async -> ProtocolError? {
            do { _ = try await create(name, in: parent, git: git) } catch { return error as? ProtocolError }
            return nil
        }
    }

    private static let identity = "[user]\n\tname = Ada\n\temail = ada@example.com\n"

    private func rig(config: String = identity) async throws -> Rig {
        let f = try await ManagerFixture.make()
        let file = f.temp.url.appending(path: "gitconfig")
        try config.replacing("$TEMP", with: f.temp.url.canonicalized.path).write(to: file, atomically: true, encoding: .utf8)
        let base: @Sendable () async -> [String: String] = { ["PATH": "/usr/bin:/bin", "HOME": f.temp.url.path] }
        let (cloner, creator) = await Daemon.makeProjectMakers(
            registry: f.registry, testConfig: file, base: base, manager: f.manager, store: f.store, keepAwake: nil)
        return Rig(f: f, creator: creator, cloner: cloner)
    }

    /// One that can't add what it made.
    private func failingCreator(_ r: Rig, added: Locked<[String]>) -> ProjectCreator {
        struct NoRoom: Error, LocalizedError { var errorDescription: String? { "no room" } }
        var options = ProjectCreator.Options()
        options.globalConfig = r.f.temp.url.appending(path: "gitconfig")
        return ProjectCreator(options: options, environment: { [:] }, refusal: { _ in nil }, addProject: { path, _, _ in
            added.withLock { $0.append(path) }
            throw NoRoom()
        })
    }

    // MARK: Success

    @Test func aRepositoryWithAnEmptyFirstCommit() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let space = try await r.f.manager.applySidebar(SidebarApplyParams(ops: [])).spaces.first?.id
        let project = try await r.create("moon-garden", space: space)
        #expect(project.isGitRepository && project.path == r.code.canonicalized.appending(path: "moon-garden").path)
        let folder = URL(filePath: project.path)
        #expect(try await Git().run(["log", "--format=%an <%ae> %s"], in: folder) == "Ada <ada@example.com> Initial commit\n")
        #expect(try await Git().run(["ls-tree", "HEAD"], in: folder).isEmpty)
        #expect(try await Git().run(["status", "--porcelain"], in: folder).isEmpty)
        #expect(await r.f.store.projects.map(\.id) == [project.id])
    }

    @Test(arguments: ["moon-garden", "Moon Garden's 🌱 -é"])
    func aWorktreeSessionStartsRightAway(name: String) async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let project = try await r.create(name)
        let session = try await r.f.manager.createSession(SessionCreateParams(projectID: project.id, name: "First", workspace: .newWorktree(branch: nil, baseRef: nil))).session
        guard case .worktree(let path, _, _, _) = session.workspace else {
            Issue.record("no worktree: \(session.workspace)")
            return
        }
        #expect(try await Git().run(["log", "--format=%s"], in: URL(filePath: path)) == "Initial commit\n")
    }

    @Test func withoutGitItIsAnEmptyFolder() async throws {
        let r = try await rig(config: "")
        defer { r.f.temp.remove() }
        let project = try await r.create("notes", git: false)
        #expect(!project.isGitRepository && project.name == "notes")
        #expect(try FileManager.default.contentsOfDirectory(atPath: project.path).isEmpty)
    }

    /// Nothing of the person's setup may prompt or refuse: signing, hooks.
    @Test func signingAndHooksAreLeftOut() async throws {
        let r = try await rig(config: Self.identity + "[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = /usr/bin/false\n[core]\n\thooksPath = $TEMP/hooks\n")
        defer { r.f.temp.remove() }
        try r.makeFolder("hooks")
        for hook in ["pre-commit", "reference-transaction"] {
            try FakeExecutable.install("#!/bin/sh\nexit 1\n", at: r.f.temp.url.appending(path: "hooks/\(hook)"))
        }
        #expect(try await r.create("a").isGitRepository)
    }

    // MARK: Name

    /// The typed name stays as it is, also when it equals the detected one, whatever the files say later (#1729).
    @Test(arguments: ["moon-garden", "Moon Garden"])
    func theTypedNameIsThePersons(name: String) async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let project = try await r.create("  \(name) ")
        #expect(project.name == name && URL(filePath: project.path).lastPathComponent == name)
        #expect(project.detected?.name == nil)
        try #"{"productName":"Other"}"#.write(to: URL(filePath: project.path).appending(path: "package.json"), atomically: true, encoding: .utf8)
        await r.f.manager.followIdentity(project.id)
        #expect(await r.f.store.project(project.id)?.name == name)
    }

    /// A removed project of the same folder left its name behind (#250).
    @Test func aRememberedNameDoesntComeBack() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let old = try await r.create("moon", git: false)
        _ = try await r.f.manager.renameProject(ProjectRenameParams(projectID: old.id, name: "Old Name"))
        _ = try await r.f.manager.removeProject(old.id, removeWorktrees: false, force: true)
        #expect(try await r.create("moon").name == "moon")
    }

    @Test(arguments: ["", "  ", ".", "..", "a/b", "a\u{7}b", String(repeating: "x", count: 300)])
    func aNameThatIsNoFolderIsRefused(name: String) async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        #expect(await r.refusal(name)?.code == .invalidRequest)
        #expect(!r.exists("Code"))
    }

    // MARK: Identity

    /// Git would make one up from the Mac's name; half of one isn't enough either.
    @Test(arguments: ["", "[user]\n\tname = Ada\n", "[user]\n\temail = ada@example.com\n"])
    func withoutAnIdentityNothingIsCreated(config: String) async throws {
        let r = try await rig(config: config)
        defer { r.f.temp.remove() }
        #expect(await r.refusal("moon", in: "New/Deeper")?.code == .gitIdentityMissing)
        #expect(!r.exists("New"))
        #expect(await r.f.store.projects.isEmpty)
        // Turned off, or set meanwhile.
        #expect(try await r.create("plain", git: false).name == "plain")
        try Self.identity.write(to: r.f.temp.url.appending(path: "gitconfig"), atomically: true, encoding: .utf8)
        #expect(try await r.create("moon", in: "New/Deeper").isGitRepository)
    }

    @Test func anIdentityOfTheFolderCounts() async throws {
        let r = try await rig(config: "[includeIf \"gitdir:$TEMP/Work/\"]\n\tpath = $TEMP/work.gitconfig\n")
        defer { r.f.temp.remove() }
        try Self.identity.write(to: r.f.temp.url.appending(path: "work.gitconfig"), atomically: true, encoding: .utf8)
        #expect(try await r.create("a", in: "Work").isGitRepository)
        #expect(await r.refusal("a", in: "Code")?.code == .gitIdentityMissing)
    }

    // MARK: Destination

    @Test func aTakenFolderIsRefusedAndUntouched() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        try r.makeFolder("Code/taken/inside")
        #expect(await r.refusal("taken")?.code == .invalidRequest)
        #expect(r.exists("Code/taken/inside") && !r.exists("Code/taken/.git"))
        try r.makeFolder("Code/empty")
        #expect(try await r.create("empty").isGitRepository)
    }

    /// An empty project's folder looks free.
    @Test func anEmptyProjectIsntCreatedAgain() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await r.create("moon", git: false)
        #expect(await r.refusal("moon")?.message.contains("already a project") == true)
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(await r.f.store.projects.count == 1)
    }

    /// Adding it would add the repository around it.
    @Test func withoutGitNotInsideARepository() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let outer = try await r.create("outer")
        #expect(await r.refusal("inner", in: "Code/outer", git: false)?.message.contains("is in a git repository") == true)
        #expect(!r.exists("Code/outer/inner"))
        let inner = try await r.create("inner", in: "Code/outer")
        #expect(inner.path == outer.path + "/inner")
    }

    @Test func twoAtOnceMakeOne() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        async let a = r.refusal("moon"), b = r.refusal("moon")
        let refusals = await [a, b].compactMap { $0 }
        #expect(refusals.map(\.code) == [.invalidRequest])
        #expect(await r.f.store.projects.count == 1)
        #expect(r.exists("Code/moon/.git"))
    }

    /// The one that comes second finds the folder taken, and its clean-up leaves the first one's alone.
    @Test func aCloneIntoTheSameFolderWaitsItsTurn() async throws {
        let r = try await rig(config: Self.identity + "[url \"file://$TEMP/none/\"]\n\tinsteadOf = https://git.test/acme/\n")
        defer { r.f.temp.remove() }
        async let refused = r.refusal("moon")
        async let clone = { () async -> ProjectClone? in
            guard let started = try? await r.cloner.start(url: "https://git.test/acme/moon", parent: r.code.path, name: "moon") else { return nil }
            return await r.cloner.finished(started.id)
        }()
        let (creation, ended) = await (refused, clone)
        // Whichever came first; the address leads nowhere, so a clone that did fails and leaves nothing.
        if creation == nil {
            #expect(r.exists("Code/moon/.git"))
            #expect(await r.f.store.projects.count == 1)
        } else {
            #expect(ended?.phase == .failed && !r.exists("Code/moon"))
        }
    }

    // MARK: Failure

    /// A daemon that stops ends git instead of waiting for it, and the folder goes.
    @Test func stoppingEndsGit() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let bin = r.f.temp.url.appending(path: "bin")
        var options = ProjectCreator.Options()
        options.git = Git(executable: bin.appending(path: "git"))
        try FakeExecutable.install("#!/bin/sh\ntouch started\nexec sleep 50\n", at: options.git.executable)
        let creator = ProjectCreator(options: options, environment: { [:] }, refusal: { _ in nil }, addProject: { _, _, _ in throw CancellationError() })
        let creation = Task { try await creator.create(name: "moon", parent: r.code.path) }
        #expect(await waitFor { r.exists("Code/moon/started") })
        await creator.stop()
        await #expect(throws: ProtocolError(code: .internalError, message: "Percolator is stopping")) { try await creation.value }
        #expect(!r.exists("Code"))
    }

    /// "Can't tell" isn't "outside": the repository around the folder would be added.
    @Test func withoutGitAnUnansweredCheckIsAFailure() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        var options = ProjectCreator.Options()
        options.git = Git(executable: r.f.temp.url.appending(path: "bin/git"))
        try FakeExecutable.install("#!/bin/sh\necho 'fatal: disk asleep' >&2\nexit 128\n", at: options.git.executable)
        let creator = ProjectCreator(options: options, environment: { [:] }, refusal: { _ in nil }, addProject: { _, _, _ in throw CancellationError() })
        let error = await #expect(throws: ProtocolError.self) { try await creator.create(name: "moon", parent: r.code.path, git: false) }
        #expect(error?.code == .gitFailed && !r.exists("Code"))
    }

    @Test func gitNeverInheritsAnotherRepository() {
        let base = ["GIT_DIR": "/repo/.git", "GIT_WORK_TREE": "/repo", "GIT_INDEX_FILE": "/i", "GIT_AUTHOR_NAME": "Ada", "GIT_TRACE": "1"]
        let daemon = Git.environment(base), host = Git.hostEnvironment(base, globalConfig: nil)
        for name in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"] { #expect(daemon[name] == nil && host[name] == nil) }
        #expect(host["GIT_AUTHOR_NAME"] == "Ada" && host["GIT_TRACE"] == nil)
    }

    @Test func aFailureOfGitLeavesNothing() async throws {
        let r = try await rig(config: Self.identity + "[init]\n\tdefaultBranch = not..valid\n")
        defer { r.f.temp.remove() }
        #expect(await r.refusal("moon", in: "New/Deeper")?.code == .gitFailed)
        #expect(!r.exists("New"))
        // A folder that was there stays, empty.
        try r.makeFolder("Code/empty")
        #expect(await r.refusal("empty")?.code == .gitFailed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: r.code.appending(path: "empty").path).isEmpty)
    }

    @Test func aProjectThatCantBeAddedLeavesNothing() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let added = Locked<[String]>([])
        let creator = failingCreator(r, added: added)
        let error = await #expect(throws: ProtocolError.self) { try await creator.create(name: "moon", parent: r.code.path) }
        #expect(error?.message == "no room")
        #expect(added.withLock { $0.count } == 1 && !r.exists("Code"))
    }

    /// What can't be removed is said, never passed over.
    @Test func filesThatStayAreNamed() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let locked = r.code.appending(path: "moon/locked")
        defer { chmod(locked.path, 0o755) } // a folder: not-an-executable
        let creator = ProjectCreator(environment: { [:] }, refusal: { _ in nil }, addProject: { path, _, _ in
            try FileManager.default.createDirectory(atPath: path + "/locked/inside", withIntermediateDirectories: true)
            chmod(path + "/locked", 0o555) // a folder: not-an-executable
            throw ProtocolError(code: .internalError, message: "No.")
        })
        let error = await #expect(throws: ProtocolError.self) { try await creator.create(name: "moon", parent: r.code.path, git: false) }
        #expect(error?.message.hasPrefix("No. Some of its files may still be in /") == true)
        #expect(r.exists("Code/moon/locked/inside"))
    }

    @Test func aStoppingDaemonMakesNothing() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        await r.creator.stop()
        #expect(await r.refusal("moon")?.code == .internalError)
        #expect(!r.exists("Code"))
    }

    // MARK: Request

    @Test func theRequestIsRouted() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        func handler(_ creator: ProjectCreator?) -> RequestHandler {
            RequestHandler(
                manager: r.f.manager, store: r.f.store, agents: r.f.agents, terminals: r.f.terminals, hostID: ManagerFixture.host, gate: .test, creator: creator)
        }
        let request = Request.projectCreate(ProjectCreateParams(name: "moon", parent: r.code.path, git: false))
        guard case .failure = await handler(nil).handle(request) else {
            Issue.record("a handler without a creator created")
            return
        }
        guard case .project(let project) = await handler(r.creator).handle(request) else {
            Issue.record("no project")
            return
        }
        #expect(project.name == "moon" && !project.isGitRepository)
    }
}
