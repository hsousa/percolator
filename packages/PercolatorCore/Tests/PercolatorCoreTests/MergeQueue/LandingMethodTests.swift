import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// How a project's work lands (#1598, ADR 0065): the first landing asks, the answer is the person's setting, and the queue
/// takes nothing where work lands another way.
@Suite(.timeLimit(.minutes(1))) struct LandingMethodTests {
    private func refusal(_ body: () async throws -> Void) async -> ProtocolError? {
        do {
            try await body()
            return nil
        } catch { return error as? ProtocolError }
    }

    private func answer(_ rig: MergeQueueRig, _ queue: MergeQueue, _ method: LandingMethod?, verify: String? = nil, shares: Bool = false) async throws {
        let request = try #require(await rig.request(queue))
        try await queue.answerConsent(MergeQueueConsentAnswerParams(
            projectID: rig.project.id, requestID: request.id, allow: true, verify: verify, landed: request.landed, method: method, shares: shares))
        await queue.waitUntilIdle(rig.project.id)
    }

    private func setting(_ rig: MergeQueueRig, _ key: ProjectSettingKey = .landingMethod) async -> ProjectSettingEntry? {
        await rig.f.store.project(rig.project.id)?.settings?[key]
    }

    private func choose(_ rig: MergeQueueRig, _ method: LandingMethod) async throws {
        _ = try await rig.f.update(rig.project, .landingMethod, user: .set(.string(method.rawValue)))
    }

    // MARK: The card

    @Test func theFirstLandingAsksHowAndTheQueueIsStored() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"), verify: rig.verify())
        #expect(await rig.request(queue)?.asksMethod == true)
        #expect(await queue.landing(of: rig.project.id)?.method == nil)
        try await answer(rig, queue, .queue, verify: rig.verify())
        #expect(await queue.state(of: entry) == .landed)
        #expect(await setting(rig) == ProjectSettingEntry(user: .string("queue")))
        // Turned off, the queue asks for its approval only: how is said.
        try await queue.forgetConsent(rig.project.id)
        #expect(try await rig.submit(queue, try await rig.session("b"), verify: "make").awaitsConsent == true)
        let again = try #require(await rig.request(queue))
        #expect(again.asksMethod == nil)
        let params = MergeQueueConsentAnswerParams(projectID: rig.project.id, requestID: again.id, allow: true, verify: "make", method: .leave)
        #expect(await refusal { try await queue.answerConsent(params) }?.code == .invalidRequest)
    }

    @Test(arguments: [LandingMethod.pullRequest, .leave])
    func anotherWayGivesEverythingBackAndClosesTheQueue(_ method: LandingMethod) async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let queue = try await rig.connected()
        let a = try await rig.session("a")
        let first = try await rig.submit(queue, a, verify: "one")
        let second = try await rig.submit(queue, try await rig.session("b"), verify: "two")
        try await answer(rig, queue, method, shares: true)
        let mine = await queue.entry(first.id, in: rig.project.id)?.failure
        #expect(mine?.kind == .method && mine?.method == method && mine?.shares == true)
        // Only the asking session's agent shares it.
        let other = await queue.entry(second.id, in: rig.project.id)
        #expect(other?.state == .returned && other?.failure?.method == method && other?.failure?.shares == nil)
        #expect(try await queue.consent(of: rig.project.id) == nil)
        #expect(await setting(rig) == ProjectSettingEntry(user: .string(method.rawValue)))
        #expect(await rig.request(queue) == nil)
        #expect(try await rig.keptRefs().isEmpty)
        let refused = await refusal { _ = try await rig.submit(queue, a, verify: "one") }
        #expect(refused?.code == .invalidRequest && refused?.message == LandingText.refusal(method))
        #expect(rig.runs.isEmpty)
        #expect(try await rig.tip() == before)
    }

    /// The queue for everyone: approved and stored, but the asking work waits for the commit that says so.
    @Test func theQueueForEveryoneComesBackOnceToBeCommitted() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let session = try await rig.session("a")
        let asking = try await rig.submit(queue, session, verify: rig.verify())
        let other = try await rig.submit(queue, try await rig.session("b"), verify: rig.verify())
        try await answer(rig, queue, .queue, verify: rig.verify(), shares: true)
        let back = await queue.entry(asking.id, in: rig.project.id)
        #expect(back?.state == .returned && back?.failure == .lands(by: .queue, shares: true))
        #expect(await queue.state(of: other) == .landed)
        try await rig.commit([".percolator.json": #"{"landing": {"method": "queue"}}"#], "share", in: rig.checkout(session))
        #expect(try await rig.submit(queue, session).state == .landed)
    }

    /// An app from before this version shows the queue's card: its answer is about the queue, and stores no setting.
    @Test func anOlderAppsAnswerApprovesTheQueueOnly() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"), verify: rig.verify())
        try await answer(rig, queue, nil, verify: rig.verify())
        #expect(await queue.state(of: entry) == .landed)
        #expect(await setting(rig) == ProjectSettingEntry())
        // Approved is said: agents hear of the queue, and nobody is asked how.
        #expect(await queue.landing(of: rig.project.id)?.method == .queue)
        #expect(try await rig.submit(queue, try await rig.session("b"), verify: "make other").awaitsConsent == true)
        #expect(await rig.request(queue)?.asksMethod == nil)
    }

    @Test func notNowStoresNothingAndAsksAgain() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let session = try await rig.session("a")
        _ = try await rig.submit(queue, session, verify: "make")
        try await rig.answer(queue, allow: false, verify: nil)
        #expect(await setting(rig) == ProjectSettingEntry())
        _ = try await rig.submit(queue, session, verify: "make")
        #expect(await rig.request(queue)?.asksMethod == true)
    }

    /// A choice that can't be stored changes nothing: the card stays, no agent is told.
    @Test func aChoiceThatCantBeStoredGivesNothingBack() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"), verify: "make")
        try GitFixture.write("{ not json", to: ".percolator.local.json", in: rig.f.repo)
        #expect(await refusal { try await answer(rig, queue, .pullRequest) } != nil)
        #expect(await queue.entry(entry.id, in: rig.project.id)?.state == .waiting)
        #expect(await rig.request(queue)?.asksMethod == true)
    }

    /// The approval says it too, so the queue goes on without the setting.
    @Test func theQueueIsApprovedEvenWhenTheSettingCantBeStored() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"), verify: rig.verify())
        try GitFixture.write("{ not json", to: ".percolator.local.json", in: rig.f.repo)
        try await answer(rig, queue, .queue, verify: rig.verify())
        #expect(await queue.state(of: entry) == .landed)
        #expect(await queue.landing(of: rig.project.id)?.method == .queue)
    }

    /// Stored beside a value nobody trusted, it is withheld with it: said, not taken as an answer.
    @Test func aChoiceThatDoesntApplyIsSaid() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"), verify: "make")
        try GitFixture.write(#"{"agent": {"env": {"A": "b"}}}"#, to: ".percolator.local.json", in: rig.f.repo)
        #expect(await refusal { try await answer(rig, queue, .leave) }?.message.contains("haven't trusted") == true)
        #expect(await queue.entry(entry.id, in: rig.project.id)?.state == .waiting)
    }

    // MARK: The setting

    /// Closed by the person, the queue doesn't open again because their file lost its trust.
    @Test func losingTheFilesTrustPushesNothing() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let queue = try await rig.approved()
        try await choose(rig, .leave)
        await queue.configChanged(rig.project.id)
        try GitFixture.write(#"{"landing": {"method": "queue"}}"#, to: ".percolator.local.json", in: rig.f.repo)
        #expect(try await rig.submit(queue, try await rig.session("a"), verify: rig.verify()).awaitsConsent == true)
        #expect(await rig.request(queue)?.asksMethod == true)
        #expect(try await rig.tip() == before)
    }

    /// The settings page hears what the branch says, approved or not.
    @Test func theBranchsWayIsPublishedWithoutAnApproval() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        try await rig.moveMain([".percolator.json": #"{"landing": {"when": "finished"}}"#])
        try await GitFixture.git(["fetch", "--quiet", "origin"], in: rig.f.repo)
        _ = try await rig.submit(queue, try await rig.session("a"), verify: "make")
        try await answer(rig, queue, .pullRequest)
        await queue.publishNow(rig.project.id)
        let shown = await rig.f.store.snapshot.mergeQueues.first
        #expect(shown?.consent == nil && shown?.shared?.when == "finished")
    }

    @Test func aWayTheTargetBranchSharesAppliesWithoutAsking() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        try await rig.moveMain([".percolator.json": #"{"landing": {"method": "pullRequest", "when": "finished"}}"#])
        try await GitFixture.git(["fetch", "--quiet", "origin"], in: rig.f.repo)
        let session = try await rig.session("a")
        #expect(await refusal { _ = try await rig.submit(queue, session) }?.message == LandingText.refusal(.pullRequest))
        let landing = await queue.landing(of: rig.project.id)
        #expect(landing?.method == .pullRequest && landing?.landsWhenFinished == false && landing?.shared.when == "finished")
        // The person's own goes first; the queue's approval is still asked for.
        try await choose(rig, .queue)
        #expect(try await rig.submit(queue, session, verify: "make").awaitsConsent == true)
        #expect(await rig.request(queue)?.asksMethod == nil)
    }

    @Test func changingTheWayGivesBackWhatWaitsAndWhatIsChecked() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let queue = try await rig.approved()
        let reached = Shared(false)
        await queue.hold(at: .beforePush, reached)
        let running = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { reached.value })
        let waiting = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("b").id))
        try await choose(rig, .pullRequest)
        await queue.waitUntilIdle(rig.project.id)
        for entry in [running, waiting] {
            #expect(await queue.entry(entry.id, in: rig.project.id)?.failure == .lands(by: .pullRequest))
        }
        #expect(try await queue.snapshot(rig.project.id).record.pause == nil)
        #expect(try await rig.tip() == before)
        #expect(try await rig.keptRefs().isEmpty)
        // The approval went with the queue: chosen again, it asks again.
        await queue.setHook(nil)
        #expect(try await queue.consent(of: rig.project.id) == nil)
        try await choose(rig, .queue)
        #expect(try await rig.submit(queue, try await rig.session("c"), verify: "make").awaitsConsent == true)
    }

    @Test func aStartedPushFinishesWhateverTheWayIsNow() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        let reached = Shared(false), gate = Shared(false)
        await queue.hold(at: .pushStarted, reached, gate: gate)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { reached.value })
        try await choose(rig, .leave)
        gate.value = true
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
    }

    @Test func onlyThePersonChangesIt() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        for (key, value) in [(ProjectSettingKey.landingMethod, "queue"), (.landingWhen, "finished")] {
            for shared in [false, true] {
                #expect(await refusal {
                    _ = try await rig.f.manager.agentProjectSettings(session: session.id, changes: [key: .set(.string(value))], shared: shared)
                }?.code == .personRequired)
            }
            #expect(await refusal { _ = try await rig.f.update(rig.project, key, user: .set(.string("soon"))) }?.code == .invalidRequest)
            #expect(await refusal { _ = try await rig.f.update(rig.project, key, user: .set(.bool(true))) }?.code == .invalidRequest)
        }
        // Written into the file behind the daemon's back it waits for the person's trust.
        try GitFixture.write(#"{"landing": {"method": "queue", "when": "finished"}}"#, to: ".percolator.local.json", in: rig.f.repo)
        let landing = await rig.f.manager.landingSettings(rig.project.id, files: [])
        #expect(landing?.method == nil && landing?.landsWhenFinished == false)
    }

    /// Picking for oneself what the folder's shared file has is a choice, not a withheld value moved around.
    @Test func thePersonsPickOfTheSharedValueApplies() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        _ = try await rig.f.update(rig.project, .landingWhen, shared: .set(.string("finished")))
        #expect(await rig.f.manager.landingSettings(rig.project.id, files: [])?.landsWhenFinished == false)
        _ = try await rig.f.update(rig.project, .landingWhen, user: .set(.string("finished")))
        #expect(await setting(rig, .landingWhen)?.userApplied == true)
        #expect(await rig.f.manager.landingSettings(rig.project.id, files: [])?.landsWhenFinished == true)
    }

    // MARK: Words

    @Test func eachWayHasItsOwnOrders() {
        func launch(_ method: LandingMethod?, finished: Bool = false) -> String {
            LandingText.launch(LandingSettings(
                global: LandingFile(landing: LandingConfig(method: method?.rawValue, when: finished ? "finished" : nil)), files: [], local: LandingFile()))
        }
        #expect(launch(nil) == LandingText.launch(nil))
        for method in [nil, LandingMethod.queue] {
            #expect(launch(method).contains("When you are asked") && launch(method).contains("Submit only work you were asked to land."))
            #expect(launch(method, finished: true).contains("without being asked") && !launch(method, finished: true).contains("Submit only"))
        }
        #expect(launch(.pullRequest).contains("open a pull request") && !launch(.pullRequest).contains("merge_queue_submit"))
        #expect(launch(.pullRequest, finished: true).contains("without being asked"))
        #expect(launch(.leave).contains("don't push or merge it"))
        for method in [nil] + LandingMethod.allCases.map(Optional.some) { #expect(launch(method).contains("what the person asks you directly goes before both")) }
    }

    @Test func aReturnedEntrySaysTheWayAndWhatToShare() {
        func body(_ method: LandingMethod, shares: Bool) -> String {
            var entry = MergeQueueEntry(
                id: "e", projectID: ProjectID(host: ManagerFixture.host, local: "p"), sessionID: SessionID(host: ManagerFixture.host, local: "s"),
                commit: String(repeating: "a", count: 40), verified: false, position: 0, state: .returned, submittedAt: ManagerFixture.now)
            entry.failure = .lands(by: method, shares: shares)
            return MergeQueueText.returnedBody(entry, branch: "main")
        }
        #expect(!body(.pullRequest, shares: false).contains("landing.method") && body(.pullRequest, shares: false).contains("open a pull request"))
        #expect(body(.pullRequest, shares: true).contains(#"set `landing.method` to "pullRequest" in `.percolator.json`"#))
        #expect(body(.leave, shares: true).contains(#""none""#))
        #expect(body(.queue, shares: true).contains("submit it again with `merge_queue_submit`"))
    }
}
