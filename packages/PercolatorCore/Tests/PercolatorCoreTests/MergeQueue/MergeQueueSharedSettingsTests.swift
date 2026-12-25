import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The target branch's own `mergeQueue` commands (#1600, ADR 0063): they apply without a pull in the project folder, once
/// the person approved exactly their text.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueSharedSettingsTests {
    private func file(verify: String? = nil, landed: String? = nil) throws -> [String: String] {
        var table: [String: String] = [:]
        table["verify"] = verify
        table["landed"] = landed
        return [".percolator.json": String(decoding: try JSONSerialization.data(withJSONObject: ["mergeQueue": table]), as: UTF8.self)]
    }

    private func log(_ rig: MergeQueueRig, _ name: String) -> String { "echo x >> '\(rig.temp.path)/\(name)'" }

    @Test func aChangedCommandHoldsEverySubmissionUntilThePersonAllowsIt() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let notifications = Shared<[HostNotification]>([])
        let queue = try await rig.approved("true", notifications)
        try await rig.moveMain(try file(verify: log(rig, "shared"), landed: log(rig, "landed")))
        // Found by the run's own fetch: nothing is checked with the old command.
        let a = try await rig.submit(queue, try await rig.session("a"))
        #expect(a.state == .waiting && a.awaitsConsent == true)
        #expect(rig.runs.isEmpty)
        let b = try await rig.submit(queue, try await rig.session("b"), verify: "make other")
        #expect(b.awaitsConsent == true)
        let request = try #require(await rig.request(queue))
        #expect(request.verify == log(rig, "shared") && request.isConfigured && request.landed == log(rig, "landed"))
        #expect(request.replaces?.verify == rig.verify() && request.replaces?.isConfigured == false && request.replaces?.landed == nil)
        #expect(await waitFor { notifications.value.map(\.kind) == [.mergeQueueConsent] })
        #expect(await rig.shown { $0.shared?.verify != nil }?.shared == MergeQueueCommands(verify: request.verify, landed: request.landed))

        try await rig.answer(queue, verify: request.verify)
        #expect(await queue.state(of: a) == .landed)
        #expect(await queue.state(of: b) == .landed)
        #expect(rig.lines("shared").count == 2 && rig.lines("landed").count == 2 && rig.runs.isEmpty)
        #expect(await rig.shown { $0.request == nil }?.consent?.landed == request.landed)
        #expect(notifications.value.count == 1)
    }

    /// Approved is the text, not the file: another change of it asks nothing.
    @Test func anotherChangeOfTheFileAsksNothing() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try await rig.moveMain(try file(verify: rig.verify()))
        _ = try await rig.submit(queue, try await rig.session("a"))
        try await rig.answer(queue, verify: try #require(await rig.request(queue)).verify)
        try await rig.moveMain([".percolator.json": "{// more\n env: {A: 'b'}, mergeQueue: {verify: \(String(decoding: try JSONEncoder().encode(rig.verify()), as: UTF8.self))}}"])
        #expect(try await rig.submit(queue, try await rig.session("b")).state == .landed)
        #expect(rig.runs.count == 2)
    }

    @Test func thePersonsOwnCommandsWinAndNeedNoAnswer() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        for (key, value) in [(ProjectSettingKey.mergeQueueVerify, rig.verify()), (.mergeQueueLanded, log(rig, "mine"))] {
            _ = try await rig.f.update(rig.project, key, user: .set(.string(value)))
        }
        try await rig.moveMain(try file(verify: log(rig, "shared"), landed: log(rig, "landed")))
        #expect(try await rig.submit(queue, try await rig.session("a")).state == .landed)
        #expect(rig.runs.count == 1 && rig.lines("mine").count == 1)
        #expect(!rig.exists("shared") && !rig.exists("landed"))
        // Theirs gone, the branch's applies: asked about.
        for key in [ProjectSettingKey.mergeQueueVerify, .mergeQueueLanded] { _ = try await rig.f.update(rig.project, key, user: .remove) }
        #expect(try await rig.submit(queue, try await rig.session("b")).awaitsConsent == true)
        #expect(await rig.request(queue)?.verify == log(rig, "shared"))
    }

    /// The landing that brings another `landed`: skipped once, and the next submission asks.
    @Test func aLandingThatChangesTheLandedCommandSkipsIt() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let session = try await rig.session("a", try file(landed: log(rig, "landed")))
        let agent = try #require(session.agents.first?.id)
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("Done.", messageID: "msg_1"), FakeLine.result("Done.")])
        try await rig.f.manager.prompt(AgentPromptParams(agentID: agent, text: "do it"))
        #expect(await waitFor { await !rig.f.agents.isInTurn(agent) && rig.f.agents.hub.conversation(agent).items.count > 1 })
        try await queue.pause(rig.project.id)
        _ = try await rig.submit(queue, session, outcome: MergeQueueOutcome(state: .done, summary: "d"))
        try await queue.setArchiveWhenLanded(MergeQueueArchiveParams(sessionID: session.id, archives: true))
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        let entry = try #require(try await queue.entries(rig.project.id).first)
        #expect(entry.state == .landed && entry.notice?.contains("needs your approval") == true)
        #expect(entry.notice?.contains("Not archived") == false, "nothing failed")
        #expect(await rig.f.store.session(session.id)?.status == .archived)
        #expect(!rig.exists("landed"))
        // Archived by then, its transcript still says both (#1604).
        let said = rig.f.agents.hub.conversation(agent).items.compactMap { if case .notice(let notice) = $0 { notice.text } else { nil } }
        #expect(said.count == 2 && said.first?.hasPrefix("Landed on main as") == true && said.last?.contains("needs your approval") == true, "\(said)")
        #expect(try await rig.submit(queue, try await rig.session("b")).awaitsConsent == true)
        #expect(await rig.request(queue)?.landed == log(rig, "landed"))
        try await rig.answer(queue, verify: rig.verify())
        #expect(rig.lines("landed").count == 1)
    }

    /// The remote's default branch became one without the approved `landed` (#1604): the request says what stops running, but
    /// never the person's own command, which stays.
    @Test(arguments: [false, true]) func aRequestSaysWhichLandedCommandGoes(_ isPersons: Bool) async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try await GitFixture.git(["branch", "next", "main"], in: rig.remote)
        if isPersons {
            _ = try await rig.f.update(rig.project, .mergeQueueLanded, user: .set(.string(log(rig, "mine"))))
        } else {
            try await rig.moveMain(try file(landed: log(rig, "landed")))
        }
        _ = try await rig.submit(queue, try await rig.session("a"))
        if !isPersons { try await rig.answer(queue, verify: rig.verify()) }
        try await GitFixture.git(["symbolic-ref", "HEAD", "refs/heads/next"], in: rig.remote)
        _ = try await rig.submit(queue, try await rig.session("b"))
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        let request = try #require(await rig.request(queue))
        #expect(request.destination.branch == "next" && request.landed == nil)
        #expect(request.replaces?.landed == (isPersons ? nil : log(rig, "landed")))
    }

    /// The landing that takes `landed` out: its script may be gone with it.
    @Test func aRemovedLandedCommandDoesntRunAndAsksNothing() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try await rig.moveMain(try file(landed: log(rig, "landed")))
        _ = try await rig.submit(queue, try await rig.session("a"))
        try await rig.answer(queue, verify: rig.verify())
        #expect(rig.lines("landed").count == 1)
        let removal = try await rig.submit(queue, try await rig.session("b", [".percolator.json": "{}"]))
        #expect(removal.state == .landed && removal.notice == nil)
        #expect(try await rig.submit(queue, try await rig.session("c")).state == .landed)
        #expect(rig.lines("landed").count == 1)
    }

    /// Gone or unreadable, the check is missed: the person is asked, never landed without.
    @Test(arguments: ["{}", "{"]) func aLostVerifyCommandAsksAgain(_ text: String) async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved(nil)
        try await rig.moveMain(try file(verify: rig.verify()))
        _ = try await rig.submit(queue, try await rig.session("a"))
        try await rig.answer(queue, verify: rig.verify())
        #expect(rig.runs.count == 1)
        try await rig.moveMain([".percolator.json": text])
        let before = try await rig.tip()
        #expect(try await rig.submit(queue, try await rig.session("b")).awaitsConsent == true)
        #expect(try await rig.tip() == before)
        let request = try #require(await rig.request(queue))
        #expect(request.verify == rig.verify() && !request.isConfigured)
    }

    /// An app that doesn't know `landed` can't approve it unseen.
    @Test func anAnswerWithoutTheShownLandedCommandIsRefused() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try await rig.moveMain(try file(landed: log(rig, "landed")))
        let held = try await rig.submit(queue, try await rig.session("a"))
        let request = try #require(await rig.request(queue))
        for landed in [nil, "other"] {
            await #expect(throws: ProtocolError.self) {
                try await queue.answerConsent(.init(projectID: rig.project.id, requestID: request.id, allow: true, verify: request.verify, landed: landed))
            }
        }
        #expect(await queue.state(of: held) == .waiting)
        #expect(try await queue.consent(of: rig.project.id)?.sharedLanded == nil)
        // Turning it down needs nothing.
        try await queue.answerConsent(.init(projectID: rig.project.id, requestID: request.id, allow: false))
        #expect(await queue.state(of: held) == .returned)
    }

    /// The tracking ref is anybody's to move: what a run fetched decides.
    @Test func aMovedTrackingRefDoesntHideTheBranchsCommand() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let old = try await rig.tip()
        let queue = try await rig.approved()
        try await rig.moveMain(try file(verify: "false"))
        try await GitFixture.git(["fetch", "--quiet", "origin"], in: rig.f.repo)
        let session = try await rig.session("a")
        try await GitFixture.git(["update-ref", "refs/remotes/origin/main", old], in: rig.f.repo)
        #expect(try await rig.submit(queue, session).awaitsConsent == true)
        #expect(rig.runs.isEmpty)
    }

    @Test func onlyRegularFilesUnderTheirExactNamesAreRead() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let git = WorktreeService()
        let shared = try await rig.moveMain(try file(verify: "one"))
        #expect(try await git.landingFiles(at: shared, repository: rig.other).map(\.mergeQueue?.verify) == ["one"])
        let both = try await rig.moveMain([".percolator.local.json": #"{"mergeQueue": {"verify": "two"}}"#])
        #expect(try await git.landingFiles(at: both, repository: rig.other).map(\.mergeQueue?.verify) == ["one", "two"])
        try FileManager.default.removeItem(at: rig.other.appending(path: ".percolator.json"))
        try FileManager.default.createSymbolicLink(atPath: rig.other.appending(path: ".percolator.json").path, withDestinationPath: ".percolator.local.json")
        try await GitFixture.commitAll("link", in: rig.other)
        #expect(try await git.landingFiles(at: "HEAD", repository: rig.other).map(\.mergeQueue?.verify) == ["two"])
        let huge = try await rig.moveMain([".percolator.local.json": #"{"mergeQueue": {"verify": "two"}}"# + String(repeating: " ", count: 1024 * 1024)])
        #expect(try await git.landingFiles(at: huge, repository: rig.other).isEmpty)
        #expect(try await git.fetchedCommit(MergeQueueTarget(remote: "origin", url: "", branch: "none"), repository: rig.other) == nil)
    }

    /// Settings git can't read are no missing approval: the queue says so, and goes on once they can be.
    @Test(arguments: [(true, "origin/main:.percolator.json"), (false, "origin/main:.percolator.json"), (true, "origin/main^{tree}")])
    func unreadableSettingsPauseTheQueue(isApproved: Bool, missing: String) async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = isApproved ? try await rig.approved() : try await rig.connected()
        try await rig.moveMain(try file(verify: "true"))
        try await GitFixture.git(["fetch", "--quiet", "origin"], in: rig.f.repo)
        let session = try await rig.session("a")
        let blob = try await GitFixture.git(["rev-parse", missing], in: rig.f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
        let object = rig.f.repo.appending(path: ".git/objects/\(blob.prefix(2))/\(blob.dropFirst(2))")
        let aside = rig.temp.appending(path: "object")
        try FileManager.default.moveItem(at: object, to: aside)
        let entry = try await rig.submit(queue, session)
        #expect(entry.state == .waiting)
        let pause = try #require(try await queue.snapshot(rig.project.id).record.pause)
        #expect(pause.reason == .internalFailure && rig.runs.isEmpty)
        #expect(await rig.shown { $0.pause != nil }?.pause?.message.isEmpty == false)
        try FileManager.default.moveItem(at: aside, to: object)
        try await queue.resume(rig.project.id)
        #expect(await rig.shown { $0.pause == nil && $0.request != nil }?.request?.verify == "true")
    }

    /// A fetch brought another command while the card was up: the answer is refused and the new card comes.
    @Test func anAnswerToAnOldCardBringsTheNewOne() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try await rig.moveMain(try file(verify: "false"))
        let held = try await rig.submit(queue, try await rig.session("a"))
        let old = try #require(await rig.shown { $0.request != nil }?.request)
        try await rig.moveMain(try file(verify: "true"))
        try await GitFixture.git(["fetch", "--quiet", "origin"], in: rig.f.repo)
        await #expect(throws: ProtocolError.self) {
            try await queue.answerConsent(.init(projectID: rig.project.id, requestID: old.id, allow: true, verify: old.verify))
        }
        #expect(await rig.shown { $0.request?.id != old.id }?.request?.verify == "true")
        #expect(await queue.state(of: held) == .waiting)
    }

    /// What the person had trusted for the queue before ADR 0063 isn't asked about again.
    @Test func anOldTrustCoversTheQueuesCommands() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        let commands = try file(verify: rig.verify(), landed: log(rig, "landed"))
        try await rig.moveMain(commands)
        try GitFixture.write(try #require(commands[".percolator.json"]), to: ".percolator.json", in: rig.f.repo)
        let items = [("mergeQueue.landed", log(rig, "landed")), ("mergeQueue.verify", rig.verify())].map { TrustItem(file: ".percolator.json", key: $0.0, value: $0.1) }
        let raw = await rig.f.manager.configs.layers(for: rig.project).layers.shared?.trustGatedItems(file: ".percolator.json") ?? []
        #expect(Set(raw) == Set(items))
        _ = try await rig.f.manager.projectSettings.update(rig.project.id) { $0.trustedConfigHash = ConfigLoader.hash(of: raw) }
        await rig.f.manager.migrateClaudeTrust()
        let consent = try #require(try await queue.consent(of: rig.project.id))
        #expect(consent.sharedVerify == rig.verify() && consent.sharedLanded == log(rig, "landed"))
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: ".percolator.json"))
        #expect(try await rig.submit(queue, try await rig.session("a")).state == .landed)
        #expect(rig.lines("landed").count == 1)
        // Once: a later answer is never overwritten.
        await queue.carryOver(rig.project.id, MergeQueueCommands(verify: "x", landed: "y"))
        #expect(try await queue.consent(of: rig.project.id)?.sharedLanded == log(rig, "landed"))
    }

    /// Before ADR 0063 one hash covered these commands and the rest: the rest stays trusted.
    @Test func anApprovalThatCoveredTheCommandsKeepsTheRestTrusted() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(#"{"mergeQueue": {"verify": "make"}, "env": {"A": "b"}}"#, to: ".percolator.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        func item(_ key: String, _ value: String) -> TrustItem { TrustItem(file: ".percolator.json", key: key, value: value) }
        func trust(_ hash: String) async throws -> TrustState {
            _ = try await f.manager.projectSettings.update(project.id) { $0.trustedConfigHash = hash }
            await f.manager.migrateClaudeTrust()
            return await f.manager.configs.trustStatus(for: try #require(await f.store.project(project.id))).state
        }
        #expect(try await trust(ConfigLoader.hash(of: [item("env.A", "b"), item("mergeQueue.verify", "make")])) == .trusted)
        // Changed since: reviewed again.
        #expect(try await trust(ConfigLoader.hash(of: [item("env.A", "c"), item("mergeQueue.verify", "make")])) == .changed)
    }
}
