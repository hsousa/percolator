import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1342: with no base picked or configured, a new worktree starts from the default branch as the remote has it, unless
/// the local one holds commits the remote doesn't.
@Suite(.timeLimit(.minutes(1))) struct FreshWorktreeBaseTests {
    private struct Rig {
        let f: ManagerFixture
        let project: Project

        static func make(origin: Bool = true) async throws -> Rig {
            let f = try await ManagerFixture.make()
            if origin { try await GitFixture.addOrigin(to: f.repo) }
            return Rig(f: f, project: try await f.manager.addProject(path: f.repo.path))
        }

        var remote: URL {
            f.repo.deletingLastPathComponent().appending(path: "\(f.repo.lastPathComponent)-origin.git", directoryHint: .isDirectory)
        }

        /// Pushes a commit adding `name` from another clone: this repository hasn't fetched it.
        func pushElsewhere(_ name: String) async throws -> String {
            let other = f.temp.url.appending(path: "other-\(name)", directoryHint: .isDirectory)
            try await GitFixture.git(["clone", remote.path, other.path], in: f.temp.url)
            try await GitFixture.commitFile(name, in: other)
            try await GitFixture.git(["push", "origin", "main"], in: other)
            return try await head(of: other)
        }

        func head(of directory: URL, _ ref: String = "HEAD") async throws -> String {
            try await GitFixture.git(["rev-parse", ref], in: directory).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func worktree(baseRef: String? = nil) async throws -> (head: String, storedBase: String?, branch: String) {
            let session = try await f.manager.createSession(
                SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: baseRef))
            ).session
            guard case let .worktree(path, branch?, stored, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
            return (try await head(of: URL(fileURLWithPath: path, isDirectory: true)), stored, branch)
        }

        func upstream(of branch: String) async throws -> String {
            try await GitFixture.git(["for-each-ref", "--format=%(upstream)", "refs/heads/\(branch)"], in: f.repo)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    @Test func aLocalBranchBehindStartsFromTheFetchedUpstream() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let local = try await rig.head(of: rig.f.repo)
        let remote = try await rig.pushElsewhere("Landed.txt")

        let made = try await rig.worktree()
        #expect(made.head == remote)
        #expect(made.storedBase == "origin/main")
        #expect(try await rig.upstream(of: made.branch) == "")
        // The main checkout never moves.
        #expect(try await rig.head(of: rig.f.repo) == local)
        #expect(try await rig.head(of: rig.f.repo, "main") == local)
    }

    @Test func aMainCheckoutOnAFeatureBranchStillStartsFromTheDefaultBranch() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let main = try await rig.head(of: rig.f.repo)
        try await GitFixture.git(["switch", "-c", "feature"], in: rig.f.repo)
        try await GitFixture.commitFile("Feature.txt", in: rig.f.repo)

        let made = try await rig.worktree()
        #expect(made.head == main)
        #expect(made.storedBase == "origin/main")
    }

    @Test func aLocalBranchAheadIsUsed() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await GitFixture.commitFile("Unpushed.txt", in: rig.f.repo)

        let made = try await rig.worktree()
        #expect(made.head == (try await rig.head(of: rig.f.repo)))
        #expect(made.storedBase == "main")
    }

    @Test func aDivergedLocalBranchIsUsed() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        _ = try await rig.pushElsewhere("Landed.txt")
        try await GitFixture.commitFile("Unpushed.txt", in: rig.f.repo)

        let made = try await rig.worktree()
        #expect(made.head == (try await rig.head(of: rig.f.repo)))
        #expect(made.storedBase == "main")
    }

    @Test func anUnreachableRemoteUsesTheCachedUpstream() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let cached = try await rig.head(of: rig.f.repo)
        try FileManager.default.removeItem(at: rig.remote)

        let made = try await rig.worktree()
        #expect(made.head == cached)
        #expect(made.storedBase == "origin/main")
    }

    @Test func withoutARemoteTheLocalDefaultBranchIsUsed() async throws {
        let rig = try await Rig.make(origin: false)
        defer { rig.f.temp.remove() }
        let main = try await rig.head(of: rig.f.repo)
        try await GitFixture.git(["switch", "-c", "feature"], in: rig.f.repo)
        try await GitFixture.commitFile("Feature.txt", in: rig.f.repo)

        let made = try await rig.worktree()
        #expect(made.head == main)
        #expect(made.storedBase == "main")
    }

    /// The remote's default is `develop`: it wins over the local `main`, whether or not `develop` exists locally.
    @Test(arguments: [true, false])
    func theRemotesDefaultBranchWinsOverALocalMain(hasLocal: Bool) async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await GitFixture.git(["switch", "-c", "develop"], in: rig.f.repo)
        try await GitFixture.commitFile("Develop.txt", in: rig.f.repo)
        try await GitFixture.git(["push", "-u", "origin", "develop"], in: rig.f.repo)
        try await GitFixture.git(["remote", "set-head", "origin", "develop"], in: rig.f.repo)
        try await GitFixture.git(["switch", "main"], in: rig.f.repo)
        if !hasLocal { try await GitFixture.git(["branch", "-D", "develop"], in: rig.f.repo) }
        // Pushed by someone else, so only a fetch finds it.
        let other = rig.f.temp.url.appending(path: "other", directoryHint: .isDirectory)
        try await GitFixture.git(["clone", "--branch", "develop", rig.remote.path, other.path], in: rig.f.temp.url)
        try await GitFixture.commitFile("Landed.txt", in: other)
        try await GitFixture.git(["push", "origin", "develop"], in: other)

        let made = try await rig.worktree()
        #expect(made.head == (try await rig.head(of: other)))
        #expect(made.storedBase == "origin/develop")
        #expect(try await rig.upstream(of: made.branch) == "")
    }

    @Test func aPickedBaseIsUsedAsIsWithoutFetching() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let local = try await rig.head(of: rig.f.repo)
        _ = try await rig.pushElsewhere("Landed.txt")

        let made = try await rig.worktree(baseRef: "main")
        #expect(made.head == local)
        #expect(made.storedBase == "main")
        #expect(try await rig.head(of: rig.f.repo, "origin/main") == local)
    }

    /// The picker's first row sends the default base by name: it is fetched like the default.
    @Test func pickingTheDefaultBaseFetchesItAndTracksNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let remote = try await rig.pushElsewhere("Landed.txt")
        let made = try await rig.worktree(baseRef: "origin/main")
        #expect(made.head == remote)
        #expect(made.storedBase == "origin/main")
        #expect(try await rig.upstream(of: made.branch) == "")
    }

    @Test func aConfiguredBaseIsUsedAsIs() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let local = try await rig.head(of: rig.f.repo)
        _ = try await rig.pushElsewhere("Landed.txt")
        try GitFixture.write(#"{"worktrees": {"baseRef": "main"}}"#, to: ".percolator.local.json", in: rig.f.repo)

        let made = try await rig.worktree()
        #expect(made.head == local)
        #expect(made.storedBase == "main")
    }

    /// The branch picker's first base is what the default would use.
    @Test func theBranchListNamesTheDefaultBase() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let listed = try await rig.f.manager.projectBranches(ProjectBranchesParams(projectID: rig.project.id))
        #expect(listed.defaultBase == "origin/main")
    }
}
