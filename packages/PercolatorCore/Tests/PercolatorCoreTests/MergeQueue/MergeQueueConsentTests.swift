import Foundation
import PercolatorProtocol
import PercolatorStore
import Testing
@testable import PercolatorCore

/// The person's approval (#1591, ADR 0061): nothing is checked or pushed without one that covers exactly the submission.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueConsentTests {
    private func code(_ body: () async throws -> Void) async -> ProtocolError.Code? {
        do {
            try await body()
            return nil
        } catch {
            return (error as? ProtocolError)?.code
        }
    }

    // MARK: Asking

    @Test func theFirstSubmissionIsHeldUntilThePersonAllowsIt() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let notifications = Shared<[HostNotification]>([])
        let queue = try await rig.connected(notifications)
        let session = try await rig.session("a")
        let held = try await rig.submit(queue, session, verify: rig.verify())
        #expect(held.state == .waiting && held.awaitsConsent == true)
        #expect(rig.runs.isEmpty)
        #expect(try await rig.tip() == before)
        let request = try #require(await rig.request(queue))
        #expect(request.destination == MergeQueueDestination(remote: "origin", url: rig.remote.path, branch: "main"))
        #expect(request.verify == rig.verify() && request.sessionID == session.id && !request.isConfigured && request.replaces == nil)
        #expect(await rig.shown { $0.request != nil }?.request == request)
        #expect(await waitFor { notifications.value.map(\.kind) == [.mergeQueueConsent] })

        try await rig.answer(queue, verify: request.verify)
        #expect(await queue.state(of: held) == .landed)
        #expect(rig.runs.count == 1)
        #expect(await rig.shown { $0.request == nil && !$0.recent.isEmpty }?.consent?.verify == rig.verify())

        // Approved: another one, without a command or with that one, asks nothing.
        #expect(try await rig.submit(queue, try await rig.session("b")).state == .landed)
        #expect(try await rig.submit(queue, try await rig.session("c"), verify: rig.verify()).state == .landed)
        #expect(rig.runs.count == 3)
        #expect(notifications.value.count == 1)
        await queue.waitForFolder(rig.project.id)
        #expect(try await rig.revision("main", in: rig.f.repo) == rig.tip())
    }

    @Test func aHeldSubmissionIsRemovedAndReplacedLikeAnyOther() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let session = try await rig.session("a")
        let first = try await rig.submit(queue, session, verify: "one")
        let old = try #require(await rig.request(queue))
        _ = try await rig.submit(queue, session, verify: "two")
        #expect(try await queue.entries(rig.project.id).map(\.proposed) == ["two"])
        #expect(await queue.entry(first.id, in: rig.project.id) == nil)
        // The card shown for the first one approves nothing now.
        #expect(await code { try await queue.answerConsent(.init(projectID: rig.project.id, requestID: old.id, allow: true, verify: "one")) } == .notFound)
        #expect(try await queue.consent(of: rig.project.id) == nil)
        try await queue.remove(session: session.id, entryID: nil)
        #expect(await rig.request(queue) == nil)
        #expect(await rig.shown { $0.entries.isEmpty }?.request == nil)
        #expect(try await rig.keptRefs().isEmpty)
        #expect(rig.runs.isEmpty)
    }

    @Test func anEditedCommandIsTheOneThatRunsAndTheProposedOneAsksNoMore() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let session = try await rig.session("a")
        _ = try await rig.submit(queue, session, verify: "false")
        try await rig.answer(queue, verify: rig.verify())
        #expect(try await rig.log().first == "a")
        #expect(try await rig.submit(queue, try await rig.session("b"), verify: "false").state == .landed)
        #expect(rig.runs.count == 2)
    }

    @Test func anotherCommandAsksAgainAndHoldsOnlyItsOwnSubmission() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        let odd = try await rig.submit(queue, try await rig.session("odd"), verify: "make other")
        #expect(odd.awaitsConsent == true)
        let request = try #require(await rig.request(queue))
        #expect(request.verify == "make other" && request.replaces?.verify == rig.verify())
        // The approved command still lands others.
        #expect(try await rig.submit(queue, try await rig.session("b")).state == .landed)
        // Kept as it was: the answered command applies, and that proposal asks no more.
        try await rig.answer(queue, verify: rig.verify())
        #expect(await queue.state(of: odd) == .landed)
        #expect(rig.runs.count == 2)
        #expect(try await rig.submit(queue, try await rig.session("c"), verify: "make other").state == .landed)
    }

    @Test func withoutChecksNothingRuns() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"), verify: rig.verify("false"))
        try await rig.answer(queue, verify: " \n ")
        #expect(await queue.state(of: entry) == .landed)
        #expect(rig.runs.isEmpty)
        #expect(try await queue.consent(of: rig.project.id)?.verify == nil)
    }

    @Test func aDeclinedSubmissionGoesBackAndNothingIsStored() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"), verify: "make")
        try await rig.answer(queue, allow: false, verify: nil)
        let declined = try #require(await queue.entry(entry.id, in: rig.project.id))
        #expect(declined.state == .returned && declined.failure?.kind == .declined)
        #expect(try await queue.consent(of: rig.project.id) == nil)
        #expect(await rig.request(queue) == nil)
        #expect(try await rig.tip() == before)
        #expect(try await rig.keptRefs().isEmpty)
        // Asked anew when it is submitted again.
        #expect(try await rig.submit(queue, try #require(await rig.f.store.session(entry.sessionID)), verify: "make").awaitsConsent == true)
    }

    // MARK: What the approval is about

    @Test func aRemotePointedElsewhereAsksAgainAndGetsNothing() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        let elsewhere = rig.temp.appending(path: "elsewhere.git", directoryHint: .isDirectory)
        try await GitFixture.git(["clone", "--quiet", "--bare", rig.remote.path, elsewhere.path], in: rig.temp)
        let before = try await rig.tip()
        try await GitFixture.git(["remote", "set-url", "origin", elsewhere.path], in: rig.f.repo)
        let entry = try await rig.submit(queue, try await rig.session("a"))
        #expect(entry.awaitsConsent == true)
        let request = try #require(await rig.request(queue))
        #expect(request.destination.url == elsewhere.path && request.replaces?.destination.url == rig.remote.path)
        #expect(try await rig.tip() == before)
        #expect(try await rig.revision("main", in: elsewhere) == before)
        try await rig.answer(queue, verify: request.verify)
        #expect(await queue.state(of: entry) == .landed)
        #expect(try await rig.tip() == before)
        #expect(try await rig.revision("main", in: elsewhere) != before)
    }

    /// Paused because the remote's default branch changed; resumed, the person is asked about the new one.
    @Test func resumingAfterTheDefaultBranchChangedAsksAboutTheNewOne() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let notifications = Shared<[HostNotification]>([])
        let queue = try await rig.approved("true", notifications)
        try await GitFixture.git(["branch", "next", "main"], in: rig.remote)
        try await GitFixture.git(["symbolic-ref", "HEAD", "refs/heads/next"], in: rig.remote)
        let entry = try await rig.submit(queue, try await rig.session("a"))
        #expect(try await queue.snapshot(rig.project.id).record.pause?.reason == .settings)
        #expect(await waitFor { notifications.value.map(\.kind) == [.mergeQueuePaused] })
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .waiting)
        let request = try #require(await rig.request(queue))
        #expect(request.destination.branch == "next" && request.replaces?.destination.branch == "main")
        try await rig.answer(queue, verify: request.verify)
        #expect(await queue.state(of: entry) == .landed)
        #expect(try await rig.revision("next", in: rig.remote) != (try await rig.tip()))
    }

    /// The branch went away while a push had no answer yet: the entry doesn't stay `pushing` for good, holding its session.
    @Test(arguments: [false, true]) func aPushToABranchThatIsGoneIsLetGo(_ landed: Bool) async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let head = try await rig.revision("HEAD", in: rig.checkout(session))
        try await queue.pause(rig.project.id)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: session.id))
        try await GitFixture.git(["branch", "-m", "main", "trunk"], in: rig.remote)
        try await GitFixture.git(["symbolic-ref", "HEAD", "refs/heads/trunk"], in: rig.remote)
        if landed { try await GitFixture.git(["push", "--quiet", "origin", "HEAD:trunk"], in: rig.checkout(session)) }
        // As a push cut off before its answer leaves it.
        try await queue.change(rig.project.id) { _, entries in
            entries[0].state = .pushing
            entries[0].attempted = [head]
        }
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .waiting)
        #expect(try await queue.snapshot(rig.project.id).record.pause?.reason == .settings)
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        let request = try #require(await rig.request(queue))
        #expect(request.destination.branch == "trunk")
        try await rig.answer(queue, verify: request.verify)
        #expect(await queue.state(of: entry) == .landed)
        #expect(await queue.entry(entry.id, in: rig.project.id)?.pushes == (landed ? 0 : 1))
        #expect(try await rig.revision("trunk", in: rig.remote) == head)
    }

    @Test func theTargetIsOriginOrTheOnlyRemoteWithOnePushURL() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        #expect(try await queue.resolveTarget(rig.project) == rig.target)
        try await GitFixture.git(["remote", "rename", "origin", "hub"], in: rig.f.repo)
        #expect(try await queue.resolveTarget(rig.project).remote == "hub")
        try await GitFixture.git(["remote", "add", "fork", rig.remote.path], in: rig.f.repo)
        #expect(await code { _ = try await queue.resolveTarget(rig.project) } == .invalidRequest)
        try await GitFixture.git(["remote", "remove", "fork"], in: rig.f.repo)
        try await GitFixture.git(["remote", "set-url", "--add", "--push", "hub", "/one"], in: rig.f.repo)
        try await GitFixture.git(["remote", "set-url", "--add", "--push", "hub", "/two"], in: rig.f.repo)
        #expect(await code { _ = try await queue.resolveTarget(rig.project) } == .invalidRequest)
        try await GitFixture.git(["remote", "remove", "hub"], in: rig.f.repo)
        try await GitFixture.git(["remote", "add", "hub", "/gone\u{202E}"], in: rig.f.repo)
        try await GitFixture.git(["symbolic-ref", "refs/remotes/hub/HEAD", "refs/remotes/hub/main"], in: rig.f.repo)
        #expect(await code { _ = try await queue.resolveTarget(rig.project) } == .invalidRequest, "a URL that can't be shown")
        try await GitFixture.git(["remote", "remove", "hub"], in: rig.f.repo)
        #expect(await code { _ = try await queue.resolveTarget(rig.project) } == .invalidRequest)
    }

    @Test func commandsThatCantBeShownAreRefused() throws {
        #expect(try MergeQueue.command(nil) == nil)
        #expect(try MergeQueue.command("  \n") == nil)
        #expect(try MergeQueue.command(" make\n\ttest \n") == "make\n\ttest")
        for hidden in ["make\u{202E}tset", "make\u{1B}[2K", "ma\u{200B}ke", "ma\u{0}ke", "make\rtrue"] {
            #expect(throws: ProtocolError.self) { try MergeQueue.command(hidden) }
        }
        #expect(throws: ProtocolError.self) { try MergeQueue.command(String(repeating: "a", count: MergeQueueSubmitParams.maxCommandLength + 1)) }
    }

    /// Verified with another command than the approved one: not verified.
    @Test func verifiedCountsOnlyForTheCommandThatApplies() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let session = try await rig.session("a")
        _ = try await queue.submit(MergeQueueSubmission(sessionID: session.id, verified: true, verify: "true"))
        try await rig.answer(queue, verify: rig.verify())
        #expect(try await rig.log().first == "a")
        #expect(rig.runs.count == 1)
        let other = try await rig.session("b")
        _ = try await queue.submit(MergeQueueSubmission(sessionID: other.id, verified: true, verify: rig.verify()))
        await queue.waitUntilIdle(rig.project.id)
        #expect(try await rig.log().first == "b")
        #expect(rig.runs.count == 1)
    }

    // MARK: Config

    @Test func theTrustedCommandGoesFirstAndItsAnswerCantChangeIt() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        try rig.configure("mergeQueue", ["verify": rig.verify()])
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"), verify: "false")
        let request = try #require(await rig.request(queue))
        #expect(request.verify == rig.verify() && request.isConfigured)
        await #expect(throws: ProtocolError.self) { try await rig.answer(queue, verify: "true") }
        #expect(try await queue.consent(of: rig.project.id) == nil)
        try await rig.answer(queue, verify: request.verify)
        #expect(await queue.state(of: entry) == .landed)
        #expect(rig.runs.count == 1)
        // Another proposal changes nothing, so nobody is asked.
        #expect(try await rig.submit(queue, try await rig.session("b"), verify: "other").state == .landed)
        #expect(rig.runs.count == 2)

        // Gone from the config, the approval no longer holds.
        try rig.configure("mergeQueue", nil)
        await queue.configChanged(rig.project.id)
        let held = try await rig.submit(queue, try await rig.session("c"))
        #expect(held.awaitsConsent == true)
        #expect(await rig.request(queue)?.verify == rig.verify())
        #expect(await rig.request(queue)?.isConfigured == false)
        #expect(rig.runs.count == 2)
    }

    /// A configured command is the person's: it only has to come back as a client showed it.
    @Test(arguments: ["\n", " # \u{200B}\u{202E}\r\n", " # " + String(repeating: "a", count: 3000)])
    func aConfiguredCommandIsApprovedWhateverItsWhitespaceOrLength(_ tail: String) async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        try rig.configure("mergeQueue", ["verify": rig.verify() + tail])
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"))
        // Asked without what can't be seen, so what runs is what the person sees.
        let shown = try #require(await rig.request(queue)?.verify)
        #expect(MergeQueueText.isPlain(shown))
        try await rig.answer(queue, verify: shown)
        #expect(await queue.state(of: entry) == .landed)
        #expect(rig.runs.count == 1)
    }

    /// The person changes the command during a run: checked again with the new one, not paused.
    @Test func aCommandChangedDuringARunStartsItOver() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        try rig.configure("mergeQueue", ["verify": "touch '\(rig.temp.path)/started'; sleep 600"])
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"))
        let request = try #require(await rig.request(queue))
        try await queue.answerConsent(MergeQueueConsentAnswerParams(projectID: rig.project.id, requestID: request.id, allow: true, verify: request.verify))
        #expect(await waitFor { rig.exists("started") })
        try rig.configure("mergeQueue", ["verify": rig.verify()])
        await queue.configChanged(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
        #expect(try await queue.snapshot(rig.project.id).record.pause == nil)
        #expect(rig.runs.count == 1)
    }

    /// The check of the target alone ends with the approval, without a pause the person would have to lift.
    @Test func losingTheTrustedCommandDuringATargetCheckDoesntPause() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        try rig.configure("mergeQueue", ["verify": "touch '\(rig.temp.path)/started'; sleep 600"])
        let queue = try await rig.approved()
        try await queue.pause(rig.project.id)
        await queue.configChanged(rig.project.id)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        try await queue.change(rig.project.id) { record, _ in record.checksTarget = true }
        try await queue.resume(rig.project.id)
        #expect(await waitFor { rig.exists("started") })
        try rig.configure("mergeQueue", nil)
        await queue.configChanged(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(try await queue.snapshot(rig.project.id).record.pause == nil)
        #expect(await queue.entry(entry.id, in: rig.project.id)?.awaitsConsent == true)
        // Back again: covered as before.
        try rig.configure("mergeQueue", ["verify": rig.verify()])
        await queue.configChanged(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
    }

    /// Whether the person's own file applies follows its trust: the queue hears of a change of that.
    @Test func trustingThePersonsFileAppliesIt() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try GitFixture.write(#"{"mergeQueue": {"verify": "make mine"}}"#, to: ".percolator.local.json", in: rig.f.repo)
        await rig.f.manager.refreshAllSettings()
        let held = try await rig.submit(queue, try await rig.session("a"), verify: "make other")
        #expect(held.awaitsConsent == true)
        let hash = await rig.f.manager.configs.layers(for: try #require(await rig.f.store.project(rig.project.id))).trust.hash
        #expect(hash != nil)
        try await queue.pause(rig.project.id)
        _ = try await rig.f.manager.setProjectTrust(SetTrustParams(projectID: rig.project.id, hash: hash))
        // Covered now: the approval's target with the person's own command.
        #expect(await waitFor { await queue.entry(held.id, in: rig.project.id)?.awaitsConsent == nil })
        #expect(await rig.shown { $0.request == nil && $0.consent?.isConfigured == true }?.consent?.verify == "make mine")
    }

    /// Paused and resumed before any use: clients must not keep showing the pause.
    @Test func anUnusedQueuesPauseEndsForClientsToo() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        try await queue.pause(rig.project.id)
        #expect(await rig.shown { $0.pause != nil } != nil)
        try await queue.resume(rig.project.id)
        #expect(await waitFor { await rig.f.store.snapshot.mergeQueues.first?.pause == nil })
    }

    /// Neither the project folder's file nor a branch's own decides what checks that branch.
    @Test func aSubmittedBranchCantBringItsOwnCommand() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        let own = #"{"mergeQueue": {"verify": "touch '\#(rig.temp.path)/hijacked'", "landed": "touch '\#(rig.temp.path)/hijacked'"}}"#
        try GitFixture.write(own, to: ".percolator.json", in: rig.f.repo)
        await queue.configChanged(rig.project.id)
        #expect(try await rig.submit(queue, try await rig.session("a")).state == .landed)
        #expect(rig.runs.count == 1)
        let landed = try await rig.submit(queue, try await rig.session("b", [".percolator.json": own]))
        #expect(landed.state == .landed && rig.runs.count == 2)
        // On the target now, but the person hasn't approved it.
        #expect(try await rig.submit(queue, try await rig.session("c")).awaitsConsent == true)
        #expect(rig.runs.count == 2)
        #expect(!rig.exists("hijacked"))
    }

    // MARK: Taking it back

    @Test func forgettingItStopsTheRunAndHoldsWhatWaits() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let queue = try await rig.approved()
        let reached = Shared(false)
        await queue.hold(at: .beforePush, reached)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { reached.value })
        try await queue.forgetConsent(rig.project.id)
        await queue.setHook(nil)
        await queue.waitUntilIdle(rig.project.id)
        let held = try #require(await queue.entry(entry.id, in: rig.project.id))
        #expect(held.state == .waiting && held.awaitsConsent == true)
        #expect(try await rig.tip() == before)
        // The person sees again what applied until now or was proposed; here nothing was.
        #expect(await rig.shown { $0.consent == nil }?.request != nil)
        try await rig.answer(queue, verify: rig.verify())
        #expect(await queue.state(of: entry) == .landed)
    }

    @Test func aPersonsPauseOutlivesTheirAnswer() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"), verify: rig.verify())
        try await queue.pause(rig.project.id)
        try await rig.answer(queue, verify: rig.verify())
        #expect(await queue.state(of: entry) == .waiting)
        #expect(rig.runs.isEmpty)
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
    }

    // MARK: Restarts and rows

    @Test func theRequestAndTheAnswerOutliveARestart() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let notifications = Shared<[HostNotification]>([])
        let first = try await rig.connected(notifications)
        let entry = try await rig.submit(first, try await rig.session("a"), verify: rig.verify())
        let request = try #require(await rig.request(first))
        #expect(await waitFor { notifications.value.count == 1 })
        await first.stop()

        let second = try await rig.connected(notifications)
        await second.waitUntilIdle(rig.project.id)
        #expect(await rig.request(second) == request)
        #expect(rig.runs.isEmpty)
        try await rig.answer(second, verify: request.verify)
        #expect(await second.state(of: entry) == .landed)
        #expect(notifications.value.count == 1, "asked once")
        await second.stop()

        let third = try await rig.connected(notifications)
        #expect(try await rig.submit(third, try await rig.session("b")).state == .landed)
    }

    /// A row that holds an approval nobody can read approves nothing.
    @Test func anUnreadableApprovalKeepsTheQueueOff() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let first = try await rig.approved()
        try await first.pause(rig.project.id)
        _ = try await rig.submit(first, try await rig.session("a"))
        await first.stop()
        let database = try testDatabase(in: rig.f.paths.root)
        try database.write {
            try $0.upsertMergeQueue(projectID: rig.project.id.description, json: Data(#"{"checksTarget": false, "consent": {"target": "origin", "verify": null}}"#.utf8))
        }
        let queue = try await rig.connected()
        await queue.waitUntilIdle(rig.project.id)
        await #expect(throws: (any Error).self) { try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("b").id)) }
        #expect(try await rig.tip() == before)
        #expect(rig.runs.isEmpty)
    }

    /// Rows of a daemon before #1591 hold no approval and no target.
    @Test func anOlderEntryWaitsForThePersonToo() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let engine = try await rig.queue()
        try await engine.pause(rig.project.id)
        let entry = try await engine.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        try await engine.change(rig.project.id) { _, entries in entries[0].target = nil }
        await engine.stop()
        let queue = try await rig.connected()
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .waiting)
        #expect(rig.runs.isEmpty)
        try await queue.remove(session: entry.sessionID, entryID: nil)
    }

    @Test func removingTheProjectForgetsTheApproval() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        _ = try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: false, force: true)
        let again = try await rig.f.manager.addProject(path: rig.f.repo.path)
        #expect(try await queue.consent(of: again.id) == nil)
        #expect(await rig.f.store.snapshot.mergeQueues.isEmpty)
    }
}
