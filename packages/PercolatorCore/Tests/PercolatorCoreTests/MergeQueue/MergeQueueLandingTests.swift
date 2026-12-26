import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// A run of the merge queue against real git and a local bare remote (#1590, ADR 0061).
@Suite(.timeLimit(.minutes(1))) struct MergeQueueLandingTests {
    @Test func aCleanLandingPushesTheCommitsAsSubmitted() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let base = try await rig.tip()
        let session = try await rig.session("a")
        try await rig.commit(["b.txt": "b\n"], "second", in: rig.checkout(session))
        let head = try await rig.revision("HEAD", in: rig.checkout(session))
        let queue = try await rig.queue()
        let entry = try await queue.land(session)

        #expect(entry.state == .landed)
        #expect(entry.commit == head && entry.head == head)
        #expect(try await rig.tip() == head)
        #expect(try await rig.log() == ["second", "a", "init"])
        #expect(rig.runs == ["\(base) \(head) []"])
        #expect(entry.waitSeconds != nil && entry.verifySeconds != nil && entry.pushSeconds != nil)
        #expect(rig.probe.landed.map(\.id) == [entry.id])
        #expect(rig.probe.returned.isEmpty && rig.probe.paused.isEmpty)
        #expect(rig.probe.state.withLock(\.working) == [true, false])
        #expect(try await rig.keptRefs().isEmpty)
        #expect(try await rig.isMainUntouched())
        // The builds of the queue's own worktree, outside the pool's folder, go first.
        let checkout = try #require(try await queue.snapshot(rig.project.id).record.checkout)
        #expect(checkout.hasPrefix(rig.f.paths.mergeQueueRoot.canonicalized.path + "/"))
        #expect(Set(rig.probe.state.withLock(\.prioritized)) == [checkout])
    }

    /// Acceptance: the session has no unlanded commits and its branch counts as merged, although the rebase made new ids.
    @Test func afterARebasedLandingTheSessionsBranchIsMerged() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        let submitted = try await rig.revision("HEAD", in: rig.checkout(session))
        let moved = try await rig.moveMain(["m.txt": "m\n"])
        let queue = try await rig.queue()
        let entry = try await queue.land(session, verified: true)

        let tip = try await rig.tip()
        #expect(entry.state == .landed && entry.movedCheckout == true)
        #expect(tip != submitted && entry.head == tip)
        #expect(try await rig.log() == ["a", "moved", "init"])
        // Verified by the submitter on the old base only: the command runs, told where that was.
        #expect(rig.runs.count == 1 && rig.runs[0].hasPrefix("\(moved) \(tip) [") && !rig.runs[0].hasSuffix("[]"))
        let checkout = rig.checkout(session)
        #expect(try await rig.revision("HEAD", in: checkout) == tip)
        #expect(try await rig.revision("work-a", in: checkout) == tip)
        #expect(try await GitFixture.git(["status", "--porcelain"], in: checkout).isEmpty)
        #expect(FileManager.default.fileExists(atPath: checkout.appending(path: "m.txt").path))
        // An archive that deletes the branch asks nothing: no unlanded commit is left.
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        #expect(try await rig.isMainUntouched())
    }

    @Test func aSessionThatWentOnWorkingKeepsItsCheckout() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let dirty = try await rig.session("dirty"), ahead = try await rig.session("ahead")
        try await rig.moveMain(["m.txt": "m\n"])
        let queue = try await rig.queue()
        try await queue.pause(rig.project.id)
        _ = try await queue.submit(MergeQueueSubmission(sessionID: dirty.id))
        _ = try await queue.submit(MergeQueueSubmission(sessionID: ahead.id))
        try GitFixture.write("more\n", to: "dirty.txt", in: rig.checkout(dirty))
        try await rig.commit(["next.txt": "n\n"], "next", in: rig.checkout(ahead))
        let heads = [try await rig.revision("HEAD", in: rig.checkout(dirty)), try await rig.revision("HEAD", in: rig.checkout(ahead))]
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)

        #expect(rig.probe.landed.map(\.movedCheckout) == [false, false])
        #expect(try await rig.revision("HEAD", in: rig.checkout(dirty)) == heads[0])
        #expect(try await rig.revision("HEAD", in: rig.checkout(ahead)) == heads[1])
        #expect(try String(contentsOf: rig.checkout(dirty).appending(path: "dirty.txt"), encoding: .utf8) == "more\n")
        #expect(try await rig.log() == ["ahead", "dirty", "moved", "init"])
    }

    @Test func aVerifiedCommitOnTheCurrentBaseSkipsTheChecks() async throws {
        let rig = try await MergeQueueRig.make(verify: "false")
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        let entry = try await (try await rig.queue()).land(session, verified: true)
        #expect(entry.state == .landed)
        #expect(rig.runs.isEmpty)
    }

    @Test func withoutACommandWorkLandsUnchecked() async throws {
        let rig = try await MergeQueueRig.make(verify: nil)
        defer { rig.f.temp.remove() }
        let entry = try await (try await rig.queue()).land(try await rig.session("a"))
        #expect(entry.state == .landed)
    }

    @Test func aConflictReturnsToItsSessionAndTheNextLands() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let conflicting = try await rig.session("a", ["README.md": "mine\n"]), fine = try await rig.session("b")
        let submitted = try await rig.revision("HEAD", in: rig.checkout(conflicting))
        try await rig.moveMain(["README.md": "theirs\n"])
        let queue = try await rig.queue()
        try await queue.pause(rig.project.id)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: conflicting.id))
        _ = try await queue.submit(MergeQueueSubmission(sessionID: fine.id))
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)

        let returned = try #require(rig.probe.returned.first)
        #expect(returned.id == entry.id && returned.state == .returned)
        #expect(returned.failure?.kind == .conflict)
        #expect(returned.failure?.message.contains("README.md") == true)
        #expect(rig.probe.landed.map(\.sessionID) == [fine.id])
        #expect(try await rig.log() == ["b", "moved", "init"])
        #expect(try await rig.revision("HEAD", in: rig.checkout(conflicting)) == submitted)
        #expect(try await rig.keptRefs().isEmpty)
        #expect(try await rig.isMainUntouched())
    }

    @Test func failedChecksReturnWithTheirOutput() async throws {
        let rig = try await MergeQueueRig.make(verify: "echo broken >&2; exit 3")
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let entry = try await (try await rig.queue()).land(try await rig.session("a"))
        #expect(entry.state == .returned && entry.failure?.kind == .verify)
        #expect(entry.failure?.message.contains("exit 3") == true)
        #expect(entry.failure?.output == "broken\n")
        #expect(!entry.undelivered)
        #expect(try await rig.tip() == before)
    }

    /// One entry's leftovers (changes, untracked files, a background process) never reach the next.
    @Test func theWorktreeIsResetBetweenEntries() async throws {
        let rig = try await MergeQueueRig.make(verify: "test ! -e left && ! grep -q changed README.md && touch left && echo changed > README.md")
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        for name in ["a", "b"] { #expect(try await queue.land(try await rig.session(name)).state == .landed) }
        #expect(try await rig.log() == ["b", "a", "init"])
        #expect(try await queue.snapshot(rig.project.id).record.checkout?.hasSuffix("/ptr-queue") == true)
    }

    @Test func workAlreadyOnTheTargetUnderOtherIdsLandsWithoutAPush() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a", ["a.txt": "same\n"])
        try await rig.moveMain(["m.txt": "m\n"])
        let tip = try await rig.moveMain(["a.txt": "same\n"])
        let entry = try await (try await rig.queue()).land(session)
        #expect(entry.state == .landed && entry.pushes == 0)
        #expect(try await rig.tip() == tip)
        #expect(try await rig.revision("HEAD", in: rig.checkout(session)) == tip)
    }

    /// Somebody pushed the very commit while it waited, to a remote whose `HEAD` names no branch.
    @Test func aCommitSomebodyElseLandedCountsAsLanded() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        let queue = try await rig.queue()
        try await queue.pause(rig.project.id)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: session.id))
        try await GitFixture.git(["push", "--quiet", "origin", "HEAD:main"], in: rig.checkout(session))
        try await GitFixture.git(["update-ref", "--no-deref", "HEAD", "main"], in: rig.remote)
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
        #expect(rig.runs.isEmpty && rig.probe.landed.count == 1)
    }

    /// The move waits for what the session is doing; an archived session is left alone.
    @Test func theSessionIsMovedUnderItsGuardAndNeverOnceArchived() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let busy = try await rig.session("busy"), archived = try await rig.session("archived")
        let queue = try await rig.queue()
        await rig.f.manager.waitForOperation(on: busy.id)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: busy.id))
        #expect(await waitFor { await queue.state(of: entry) == .landed })
        #expect(await staysFalse(for: .milliseconds(200)) { !rig.probe.landed.isEmpty })
        await rig.f.manager.endOperation(on: busy.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(rig.probe.landed.map(\.movedCheckout) == [true])

        try await queue.pause(rig.project.id)
        _ = try await queue.submit(MergeQueueSubmission(sessionID: archived.id))
        // An archive refuses queued work; a row may still say so.
        _ = try await rig.f.store.updateSession(archived.id) { $0.status = .archived }
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(rig.probe.landed.map(\.movedCheckout) == [true, false])
    }

    @Test func aWorktreeThatCantBeMadePauses() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        try FileManager.default.createDirectory(at: rig.f.paths.mergeQueueRoot, withIntermediateDirectories: true)
        try Data().write(to: await queue.folder(rig.project.id))
        let entry = try await queue.land(try await rig.session("a"))
        #expect(entry.state == .waiting)
        #expect(rig.probe.paused.map(\.reason) == [.internalFailure])
    }

    @Test func aFolderThatIsNoWorktreeIsReplacedAndTheRepositoryAroundItStays() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        try await queue.land(try await rig.session("a"))
        let first = try #require(try await queue.snapshot(rig.project.id).record.checkout)
        try FileManager.default.removeItem(atPath: first + "/.git")
        #expect(try await queue.land(try await rig.session("b")).state == .landed)
        let second = try #require(try await queue.snapshot(rig.project.id).record.checkout)
        #expect(second != first)
        #expect(!FileManager.default.fileExists(atPath: first))
        #expect(try await rig.isMainUntouched())
    }

    @Test func worktreeSetupRunsBeforeTheChecksAndItsFailureReturns() async throws {
        let rig = try await MergeQueueRig.make(verify: "test -e ready")
        defer { rig.f.temp.remove() }
        // Made before the setup command is set: it would run in their worktrees too.
        let a = try await rig.session("a"), b = try await rig.session("b")
        let queue = try await rig.queue()
        try rig.setUp("touch ready")
        #expect(try await queue.land(a).state == .landed)
        try rig.setUp("echo no deps; exit 4")
        let failed = try await queue.land(b)
        #expect(failed.failure?.kind == .setup)
        #expect(failed.failure?.output == "no deps\n")
    }

    /// A copy keeps what exists, and the queue's worktree lives for weeks: the project's own file wins every time.
    @Test func copiedFilesFollowTheProjects() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        rig.approve("cat local.conf >> '\(rig.temp.path)/seen'")
        try GitFixture.write("local.conf\n", to: ".git/info/exclude", in: rig.f.repo)
        let a = try await rig.session("a"), b = try await rig.session("b")
        try rig.setUp("true", copy: "local.conf")
        let queue = try await rig.queue()
        try GitFixture.write("old\n", to: "local.conf", in: rig.f.repo)
        try await queue.land(a)
        try GitFixture.write("new\n", to: "local.conf", in: rig.f.repo)
        try await queue.land(b)
        #expect(rig.lines("seen") == ["old", "new"])
    }

    /// Git leaves an untracked repository alone unless told twice.
    @Test func aRepositoryLeftInTheWorktreeIsGoneForTheNext() async throws {
        let rig = try await MergeQueueRig.make(verify: "test ! -e nested && git init --quiet nested")
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        for name in ["a", "b"] { #expect(try await queue.land(try await rig.session(name)).state == .landed) }
    }

    /// Git failing for a reason of its own is nobody's conflict.
    @Test func aRebaseThatCantSignPausesInsteadOfReturning() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        try await rig.moveMain(["m.txt": "m\n"])
        try await GitFixture.git(["config", "commit.gpgsign", "true"], in: rig.f.repo)
        try await GitFixture.git(["config", "gpg.program", "/nonexistent/gpg"], in: rig.f.repo)
        let queue = try await rig.queue()
        let entry = try await queue.land(session)
        #expect(entry.state == .waiting)
        #expect(rig.probe.paused.map(\.reason) == [.internalFailure])
        #expect(rig.probe.returned.isEmpty)
        try await GitFixture.git(["config", "commit.gpgsign", "false"], in: rig.f.repo)
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
    }

    // MARK: Submitting

    @Test func submissionsThatCantLandAreRefused() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        func code(_ id: SessionID) async -> ProtocolError.Code? {
            do {
                _ = try await queue.submit(MergeQueueSubmission(sessionID: id))
                return nil
            } catch { return (error as? ProtocolError)?.code ?? .internalError }
        }
        let root = try await rig.f.rootSession(in: rig.project.id)
        #expect(await code(root.id) == .invalidRequest, "the main checkout, on the target branch")
        #expect(await code(SessionID(host: ManagerFixture.host, local: "none")) == .notFound)
        let gone = try await rig.session("gone")
        try FileManager.default.removeItem(at: rig.checkout(gone))
        #expect(await code(gone.id) == .worktreeMissing)
        let session = try await rig.session("a")
        try GitFixture.write("x\n", to: "a.txt", in: rig.checkout(session))
        #expect(await code(session.id) == .workspaceDirty)
        try await GitFixture.git(["reset", "--quiet", "--hard", "origin/main"], in: rig.checkout(session))
        #expect(await code(session.id) == .invalidRequest, "nothing to land")
        try await rig.commit(["a.txt": "a\n"], "a", in: rig.checkout(session))
        rig.probe.state.withLock { $0.approval?.target.url = "/elsewhere" }
        #expect(await code(session.id) == .invalidRequest, "the remote isn't the approved one")
        rig.probe.state.withLock { $0.approval = nil }
        #expect(await code(session.id) == .invalidRequest, "not approved")
        #expect(try await queue.entries(rig.project.id).isEmpty)
        #expect(try await rig.keptRefs().isEmpty)
        #expect(try await rig.isMainUntouched())
    }
}
