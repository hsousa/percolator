import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1154: one commit's diff as a `DiffSource`.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CommitDiffSourceTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let sha = String(repeating: "c", count: 40)

    static func summary(files: [String] = ["a"]) -> DiffSummary {
        DiffSummary(
            sessionID: session, revision: 1, base: "0123456",
            files: files.map { DiffFileSummary(path: $0, status: .modified, additions: 1, deletions: 0, hash: "h-\($0)") }, truncated: false,
            commit: sha
        )
    }

    private func make(_ source: FakeDiffConnection, topic: SessionTopic? = nil) -> CommitDiffSource {
        CommitDiffSource(session: Self.session, sha: Self.sha, source: { source }, sleep: { _ in await Task.yield() }, topic: topic)
    }

    @Test func itFetchesTheCommitOnceAndReadsItsFilesAndBlobsFromIt() async throws {
        let source = FakeDiffConnection()
        source.enqueueCommit(.success(Self.summary()))
        source.fileResults["a"] = DiffFile(sessionID: Self.session, path: "a", hash: "h-a", isBinary: false, tooLarge: false, hunks: [])
        source.blobResults["base:a"] = DiffBlob(sessionID: Self.session, path: "a", side: .base, size: 2, data: Data([1, 2]))
        let commit = make(source)
        commit.start()
        _ = await waitFor { commit.phase == .live }
        #expect(commit.summary?.files.map(\.path) == ["a"])
        #expect(source.commitCalls == [Self.sha])

        await commit.load("a")
        await commit.load("a")
        #expect(commit.files["a"] != nil)
        #expect(source.fileTargets == [.commit(Self.sha)])

        #expect(try await commit.blob("a", side: .base, sizeOnly: false)?.data == Data([1, 2]))
        #expect(try await commit.blob("a", side: .base, sizeOnly: true)?.size == 2)
        #expect(source.blobTargets == [.commit(Self.sha)])
        #expect(try await commit.blob("unknown", side: .base, sizeOnly: false) == nil)
        await commit.stop()
    }

    @Test func aCommitTheDaemonNoLongerListsIsUnavailable() async {
        let source = FakeDiffConnection()
        source.enqueueCommit(.failure(ProtocolError(code: .notFound, message: "gone")))
        let commit = make(source)
        commit.start()
        _ = await waitFor { commit.phase == .unavailable("gone") }
        #expect(commit.summary == nil)
        await commit.stop()
    }

    @Test func aLostConnectionRetries() async {
        let source = FakeDiffConnection()
        source.enqueueCommit(.failure(ClientError.connectionClosed))
        source.enqueueCommit(.success(Self.summary()))
        let commit = make(source)
        commit.start()
        _ = await waitFor { commit.phase == .live }
        #expect(source.commitCalls.count == 2)
        await commit.stop()
    }

    @Test func itHoldsTheSessionTopicUntilStopped() async {
        let source = FakeDiffConnection()
        source.enqueueCommit(.success(Self.summary()))
        let topics = FakeTopics()
        topics.probe = { source.commitCalls.count }
        let commit = make(source, topic: SessionTopic(topics, session: Self.session))
        commit.start()
        _ = await waitFor { commit.phase == .live }
        #expect(topics.calls == [.follow(Self.session)])
        // Joined before the request went out.
        #expect(topics.probed == [0])
        await commit.stop()
        #expect(topics.calls == [.follow(Self.session), .unfollow(Self.session)])
    }

    @Test func aFailedFileReadIsReportedAndAGoneFileIsNot() async {
        let source = FakeDiffConnection()
        source.enqueueCommit(.success(Self.summary(files: ["a", "b"])))
        let commit = make(source)
        commit.start()
        _ = await waitFor { commit.phase == .live }
        // No answer for "a": `notFound`, quietly nothing.
        await commit.load("a")
        #expect(commit.failure == nil)
        #expect(commit.files["a"] == nil)
        // A path outside the commit is never asked.
        await commit.load("elsewhere")
        #expect(source.fileCalls == ["a"])
        // Any other failure is shown.
        source.fileError = ProtocolError(code: .gitFailed, message: "git broke")
        await commit.load("b")
        #expect(commit.failure == "git broke")
        // A blob of a side the commit's file lacks is nil.
        #expect((try? await commit.blob("a", side: .current, sizeOnly: false)) == .some(nil))
        await commit.stop()
    }

    @Test func aLostTopicIsJoinedAgainAndRetried() async {
        let source = FakeDiffConnection()
        source.enqueueCommit(.failure(ProtocolError(code: .notSubscribed, message: "Subscribe first")))
        source.enqueueCommit(.success(Self.summary()))
        let topics = FakeTopics()
        let commit = make(source, topic: SessionTopic(topics, session: Self.session))
        commit.start()
        _ = await waitFor { commit.phase == .live }
        #expect(source.commitCalls.count == 2)
        #expect(topics.calls.count >= 2)
        await commit.stop()
    }

    @Test func aStoppedFetchLeavesNothingRunning() async {
        let source = FakeDiffConnection()
        let commit = make(source) // every fetch fails: it keeps retrying until stopped
        commit.start()
        _ = await waitFor { source.commitCalls.count >= 2 }
        await commit.stop()
        let calls = source.commitCalls.count
        #expect(await staysFalse(for: .milliseconds(50)) { source.commitCalls.count > calls })
        await commit.stop() // twice is harmless
    }

    @Test func storeRegistriesKeyBySessionScopeAndCommit() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        let diffs = DiffSessionRegistry(store: store)
        let uncommitted = diffs.acquire(DiffSessionKey(Self.session, scope: .uncommitted))
        #expect(uncommitted.scope == .uncommitted)
        #expect(uncommitted.sessionID == Self.session)
        let commits = CommitDiffRegistry(store: store)
        let commit = commits.acquire(CommitDiffKey(Self.session, sha: Self.sha))
        #expect(commit.sha == Self.sha)
        #expect(commit.sessionID == Self.session)
        diffs.release(DiffSessionKey(Self.session, scope: .uncommitted))
        commits.release(CommitDiffKey(Self.session, sha: Self.sha))
        // A released commit stays warm until the host stops.
        #expect(commits.warmKeys == [CommitDiffKey(Self.session, sha: Self.sha)])
        commits.stopWarm()
        #expect(commits.warmKeys.isEmpty)
        #expect(commits.existing(CommitDiffKey(Self.session, sha: Self.sha)) == nil)
        await diffs.settle()
        await commits.settle()
    }
}
