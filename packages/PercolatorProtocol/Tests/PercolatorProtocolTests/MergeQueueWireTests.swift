import Foundation
import Testing
@testable import PercolatorProtocol

/// 235 (#1591, ADR 0061): the merge queue's state, requests and what older or malformed payloads read as.
@Suite(.timeLimit(.minutes(1)))
struct MergeQueueWireTests {
    static let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let date = Date(timeIntervalSince1970: 0)
    static let destination = MergeQueueDestination(remote: "origin", url: "https://x/y.git", branch: "main")
    static let consent = MergeQueueConsent(destination: destination, verify: "make test", isConfigured: true, landed: "deploy", approvedAt: date)
    static let landing = QueuedLanding(
        id: "e", sessionID: session, commit: "c1", landedCommit: "c2", state: .returned, awaitsConsent: true, outcome: .handoff, summary: "Try it",
        archivesSession: true, submittedAt: date, startedAt: date, finishedAt: date,
        failure: QueuedLanding.Failure(kind: .conflict, message: "Conflicts"), isUndeliverable: true, notice: "n")
    static let pause = MergeQueuePauseInfo(reason: .target, message: "main fails", output: "o", at: date)
    static let queue = ProjectMergeQueue(
        projectID: project, pause: pause, consent: consent,
        request: MergeQueueConsentRequest(
            id: "r", destination: destination, verify: "make", isConfigured: false, landed: "deploy", replaces: consent, asksMethod: true, sessionID: session,
            requestedAt: date),
        entries: [QueuedLanding(id: "w", sessionID: session, commit: "c3", state: .waiting, submittedAt: date)], recent: [landing],
        shared: MergeQueueCommands(verify: "make", landed: "deploy", updatesProjectFolder: false, method: "queue", when: "asked"),
        folder: ProjectFolderStatus(behind: 3, reason: .inUse, detail: "A build", hookFailure: "h"))
    static let ticket = MergeQueueTicket(landing: landing, ahead: 2, pause: pause, destination: destination, verify: "make", output: "o")
    static let log = MergeQueueLog(parts: [.init(name: "verify", text: "t", isCut: true)], summary: summary)
    static let summary = LandingSummary(
        projectID: project, entryID: "e", state: .returned, branch: "main", commit: "c2", base: "b",
        steps: [.init(kind: .checks, state: .failed, command: "make", startedAt: date, seconds: 2, skip: .passedBefore, passedAt: date, lastOutputAt: date)],
        builds: [.init(id: "xcode:1", step: .checks, label: "swift test", state: .failed, startedAt: date, seconds: 1, position: 2, rerun: .passed, rerunOf: "xcode:0")],
        buildCount: 3,
        commits: [.init(id: "c1", title: "one")], commitCount: 4, newCommits: [.init(id: "n", title: "new")], newCommitCount: 5, waitSeconds: 6,
        failure: landing.failure, notice: "n")
    static let requests: [Request] = [
        .mergeQueueSubmit(MergeQueueSubmitParams(sessionID: session, verify: "make", verified: true, outcome: .done, summary: "s")),
        .mergeQueueStatus(SessionTarget(sessionID: session)),
        .mergeQueueRemove(MergeQueueRemoveParams(sessionID: session, entryID: "e")),
        .mergeQueuePause(ProjectTarget(projectID: project)),
        .mergeQueueResume(ProjectTarget(projectID: project)),
        .mergeQueueLog(MergeQueueLogParams(projectID: project, entryID: "e")),
        .mergeQueueAnswerConsent(MergeQueueConsentAnswerParams(projectID: project, requestID: "r", allow: true, verify: "make", landed: "deploy", method: .pullRequest, shares: true)),
        .mergeQueueForgetConsent(ProjectTarget(projectID: project)),
        .mergeQueueSetArchiveWhenLanded(MergeQueueArchiveParams(sessionID: session, archives: true)),
        .mergeQueueUpdateFolder(MergeQueueUpdateFolderParams(projectID: project, force: true)),
    ]

    private func json(_ value: some Encodable) throws -> String { String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self) }
    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T { try PercolatorJSON.decoder().decode(type, from: Data(text.utf8)) }

    @Test func everythingComesBackAsSent() throws {
        #expect(try decode(ProjectMergeQueue.self, json(Self.queue)) == Self.queue)
        #expect(try decode(MergeQueueTicket.self, json(Self.ticket)) == Self.ticket)
        #expect(try decode(MergeQueueLog.self, json(Self.log)) == Self.log)
        for (id, request) in Self.requests.enumerated() {
            guard case .request(_, let back) = try decode(Envelope.self, json(Envelope.request(id: UInt64(id), request))) else {
                Issue.record("not a request")
                continue
            }
            #expect(back == request)
        }
    }

    @Test func goldenJSON() throws {
        #expect(try json(Self.queue.entries[0])
            == #"{"commit":"c3","id":"w","sessionID":"h:s","state":"waiting","submittedAt":"1970-01-01T00:00:00.000Z"}"#)
        #expect(try json(MergeQueueSubmitParams(sessionID: Self.session, summary: "s")) == #"{"outcome":"done","sessionID":"h:s","summary":"s"}"#)
        #expect(try json(MergeQueueConsentAnswerParams(projectID: Self.project, requestID: "r", allow: false))
            == #"{"allow":false,"projectID":"h:p","requestID":"r"}"#)
        #expect(try json(Envelope.event(SequencedEvent(seq: 1, event: .mergeQueueUpdated(ProjectMergeQueue(projectID: Self.project))))).contains(
            #""event":"mergeQueue.updated""#))
    }

    /// An entry in a state a newer daemon added drops itself; the rest of the queue still shows.
    @Test func aNewerDaemonsValuesNeverCostTheQueue() throws {
        let entry = try json(Self.landing)
        let future = entry.replacingOccurrences(of: #""state":"returned""#, with: #""state":"parked""#)
        let queue = try decode(
            ProjectMergeQueue.self,
            #"{"projectID":"h:p","entries":[\#(future),\#(entry)],"recent":7,"pause":{"reason":"tide","message":"m","at":"1970-01-01T00:00:00.000Z"},"consent":3}"#)
        #expect(queue.entries == [Self.landing] && queue.recent.isEmpty && queue.consent == nil)
        #expect(queue.pause?.reason == .unknown)
        #expect(try decode(QueuedLanding.Failure.self, #"{"kind":"moon","message":"m"}"#).kind == .unknown)
    }

    /// 236 (#1600): what the target branch shares is optional both ways, and malformed costs only itself.
    @Test func theBranchsCommandsAreOptional() throws {
        #expect(try json(MergeQueueCommands(landed: "deploy")) == #"{"landed":"deploy"}"#)
        #expect(try json(MergeQueueConsentAnswerParams(projectID: Self.project, requestID: "r", allow: true, landed: "deploy"))
            == #"{"allow":true,"landed":"deploy","projectID":"h:p","requestID":"r"}"#)
        let old = try decode(ProjectMergeQueue.self, #"{"projectID":"h:p","entries":[],"recent":[]}"#)
        #expect(old.shared == nil)
        let bad = try json(Self.queue).replacingOccurrences(of: #""shared":{"landed":"deploy","method":"queue","updatesProjectFolder":false,"verify":"make","when":"asked"}"#, with: #""shared":{"verify":4}"#)
        let queue = try decode(ProjectMergeQueue.self, bad)
        #expect(queue.shared == nil && queue.request == Self.queue.request && queue.consent == Self.consent)
        #expect(throws: (any Error).self) {
            try decode(MergeQueueConsentAnswerParams.self, #"{"projectID":"h:p","requestID":"r","allow":true,"landed":4}"#)
        }
    }

    /// 237 (#1605): a newer daemon's reason still shows how far behind the folder is; a malformed folder costs only itself.
    @Test func theProjectFolderIsOptional() throws {
        #expect(try json(ProjectFolderStatus(behind: 0)) == #"{"behind":0}"#)
        #expect(try json(MergeQueueUpdateFolderParams(projectID: Self.project)) == #"{"projectID":"h:p"}"#)
        #expect(try decode(ProjectMergeQueue.self, #"{"projectID":"h:p"}"#).folder == nil)
        let newer = try decode(ProjectMergeQueue.self, #"{"projectID":"h:p","folder":{"behind":2,"reason":"tide","detail":"d"}}"#)
        #expect(newer.folder == ProjectFolderStatus(behind: 2, reason: .unknown, detail: "d"))
        #expect(try decode(ProjectMergeQueue.self, #"{"projectID":"h:p","folder":{"behind":"x"},"shared":{"verify":"v"}}"#)
            == ProjectMergeQueue(projectID: Self.project, shared: MergeQueueCommands(verify: "v")))
        #expect(throws: (any Error).self) { try decode(MergeQueueUpdateFolderParams.self, #"{"projectID":"h:p","force":"yes"}"#) }
    }

    /// 239 (#1598): asked and answered only where it matters; an answer with a way nobody knows fails, never reads as the queue.
    @Test func howWorkLandsIsOptional() throws {
        #expect(LandingMethod.allCases.map(\.rawValue) == ["queue", "pullRequest", "none"])
        #expect(try json(MergeQueueConsentAnswerParams(projectID: Self.project, requestID: "r", allow: true, method: .leave, shares: true))
            == #"{"allow":true,"method":"none","projectID":"h:p","requestID":"r","shares":true}"#)
        #expect(throws: (any Error).self) {
            try decode(MergeQueueConsentAnswerParams.self, #"{"projectID":"h:p","requestID":"r","allow":true,"method":"pigeon"}"#)
        }
        #expect(LandingMethod(setting: " pullRequest ") == .pullRequest && LandingMethod(setting: "pigeon") == .leave && LandingMethod(setting: " ") == nil)
        #expect(LandingMoment(setting: "finished") == .finished && LandingMoment(setting: "soon") == .asked && LandingMoment(setting: "") == nil)
        for key in [ProjectSettingKey.landingMethod, .landingWhen] {
            #expect(key.isGitOnly && key.isLandingKey && key.isLandingChoice && !key.isCommand)
        }
    }

    /// 241 (#1607): a summary is optional, and what a newer daemon adds to one costs only itself.
    @Test func aLandingsSummaryIsOptionalAndTolerant() throws {
        #expect(try json(MergeQueueLog(parts: [])) == #"{"parts":[]}"#)
        #expect(try json(AgentNotice(level: .info, text: "t")) == #"{"level":"info","text":"t"}"#)
        #expect(try decode(MergeQueueLog.self, #"{"parts":[],"summary":{"commit":1}}"#) == MergeQueueLog(parts: []))
        #expect(try decode(AgentNotice.self, #"{"level":"info","text":"t","landing":7}"#) == AgentNotice(level: .info, text: "t"))
        let notice = AgentNotice(level: .info, text: "t", landing: Self.summary)
        #expect(try decode(AgentNotice.self, json(notice)) == notice)
        let date = "1970-01-01T00:00:00.000Z"
        let newer = try decode(LandingSummary.self, #"""
            {"projectID":"h:p","commit":"c","state":"parked","builds":[{"id":"a:1","step":"checks","label":"l","state":"melted"},{"id":3}],
             "steps":[{"kind":"polish","state":"passed","startedAt":"\#(date)"},{"kind":"checks","state":"skipped","skip":"tide","startedAt":"\#(date)"},
                      {"kind":"push","state":"floating","startedAt":"\#(date)"}]}
            """#)
        #expect(newer.state == nil && newer.steps.map(\.kind) == [.checks, .push] && newer.steps[0].skip == .unknown && newer.steps[1].state == .stopped)
        #expect(newer.builds.map(\.state) == [.ended] && newer.buildCount == 1 && newer.commitCount == 0 && newer.newCommitCount == nil)
    }

    @Test func theBuildThatFailedLastInTheFailedStepIsTheOneNamed() {
        func build(_ id: String, _ step: LandingSummary.Step.Kind, _ state: LandingSummary.Build.State) -> LandingSummary.Build {
            .init(id: id, step: step, label: id, state: state)
        }
        var summary = LandingSummary(
            projectID: Self.project, entryID: "e", commit: "c", steps: [.init(kind: .checks, state: .failed, startedAt: Self.date)],
            builds: [build("a", .checks, .failed), build("b", .checks, .failed), build("c", .checks, .passed), build("d", .setup, .failed)])
        #expect(summary.failedBuild?.id == "b" && summary.step(.checks)?.id == .checks && summary.step(.push) == nil)
        summary.steps[0].state = .passed
        #expect(summary.failedBuild == nil)
    }

    /// A lane whose tests passed on the second run isn't why the work came back; of a pair that failed, the lane itself is named.
    @Test func aBuildThatPassedOnItsSecondRunIsNotNamed() {
        func build(_ id: String, _ state: LandingSummary.Build.State = .failed, _ rerun: SlotRerun? = nil, of first: String? = nil) -> LandingSummary.Build {
            .init(id: id, step: .checks, label: id, state: state, rerun: rerun, rerunOf: first)
        }
        func named(_ builds: [LandingSummary.Build]) -> String? {
            LandingSummary(
                projectID: Self.project, entryID: "e", commit: "c", steps: [.init(kind: .checks, state: .failed, startedAt: Self.date)], builds: builds
            ).failedBuild?.id
        }
        #expect(named([build("a"), build("b", .failed, .passed), build("b2", .passed, of: "b")]) == "a")
        #expect(named([build("b", .failed, .passed), build("b2", .passed, of: "b")]) == nil)
        #expect(named([build("a"), build("a2", of: "a")]) == "a")
        #expect(named([build("a"), build("a2", .passed, of: "a")]) == "a", "exit 0 without proof")
        #expect(named([build("a2", of: "gone")]) == "a2")
    }

    /// 244 (#1615)
    @Test func aBuildsRerunIsOptionalAndTolerant() throws {
        typealias Build = LandingSummary.Build
        #expect(SlotRerun.allCases.map(\.rawValue) == ["running", "passed"])
        #expect(try json(Build(id: "a:1", step: .checks, label: "l", state: .failed)) == #"{"id":"a:1","label":"l","state":"failed","step":"checks"}"#)
        let again = Build(id: "a:1", step: .checks, label: "l", state: .failed, rerun: .running, rerunOf: "a:0")
        #expect(try decode(Build.self, json(again)) == again)
        #expect(try decode(Build.self, #"{"id":"a:1","label":"l","state":"failed","step":"checks","rerun":"thrice","rerunOf":3}"#)
            == Build(id: "a:1", step: .checks, label: "l", state: .failed))
        let run = SlotTimelineSummary(jobID: "a:1", pool: "a", ended: true, exit: 1, rerun: .passed, rerunOf: "a:0")
        #expect(try decode(SlotTimelineSummary.self, json(run)) == run)
        #expect(try decode(SlotTimelineSummary.self, #"{"jobID":"a:1","pool":"a","ended":true,"rerun":7,"rerunOf":[]}"#)
            == SlotTimelineSummary(jobID: "a:1", pool: "a", ended: true))
    }

    @Test func aWelcomeWithoutQueuesReadsNoneAndSendsNone() throws {
        let bare = Snapshot(projects: [], sessions: [])
        #expect(try !json(bare).contains("mergeQueues"))
        #expect(try decode(Snapshot.self, json(bare)).mergeQueues.isEmpty)
        let bad = try json(Snapshot(projects: [], sessions: [], mergeQueues: [Self.queue])).replacingOccurrences(of: #""projectID":"h:p""#, with: #""projectID":1"#)
        #expect(try decode(Snapshot.self, bad).mergeQueues.isEmpty)
    }

    /// The answer decides what is pushed: a missing part fails it, never reads as a yes.
    @Test func aConsentAnswerIsStrict() {
        #expect(throws: (any Error).self) { try decode(MergeQueueConsentAnswerParams.self, #"{"projectID":"h:p","requestID":"r"}"#) }
        #expect(throws: (any Error).self) { try decode(MergeQueueConsentAnswerParams.self, #"{"projectID":"h:p","allow":true}"#) }
        #expect(throws: (any Error).self) {
            try decode(MergeQueueConsentAnswerParams.self, #"{"projectID":"h:p","requestID":"r","allow":true,"verify":4}"#)
        }
    }

    @Test func aSessionsLandingIsTheOneInTheQueueFirst() {
        #expect(Self.queue.latest(of: Self.session)?.id == "w")
        #expect(ProjectMergeQueue(projectID: Self.project, recent: [Self.landing]).latest(of: Self.session)?.id == "e")
        #expect(Self.queue.latest(of: SessionID(host: HostID(rawValue: "h"), local: "other")) == nil)
        #expect(Self.queue.entries[0].isInQueue && !Self.landing.isInQueue)
    }

    @Test func theCommandsAreGitOnlyCommands() {
        #expect(ProjectSettingKey.mergeQueueVerify.rawValue == "mergeQueue.verify" && ProjectSettingKey.mergeQueueLanded.rawValue == "mergeQueue.landed")
        for key in [ProjectSettingKey.mergeQueueVerify, .mergeQueueLanded] {
            #expect(key.isCommand && key.isGitOnly && key.isLandingKey)
            var user = ProjectUserSettings()
            user[key] = .string("x")
            #expect(user.isEmpty && user[key] == nil)
        }
        let folder = ProjectSettingKey.mergeQueueUpdatesFolder
        #expect(folder.rawValue == "mergeQueue.updateProjectFolder")
        #expect(folder.isGitOnly && folder.isLandingKey && !folder.isMergeQueueCommand && !folder.isCommand)
    }

    @Test func notificationsSayWhatTheQueueNeeds() {
        func body(_ kind: NotificationKind, _ text: String?) -> String {
            NotificationText.make(.init(kind: kind, sessionName: "S", projectName: "P", body: text)).body
        }
        #expect(body(.mergeQueueConsent, "Land on main") == "Merge queue needs your approval: Land on main")
        #expect(body(.mergeQueuePaused, nil) == "Merge queue paused.")
        #expect(body(.mergeQueueReturned, "Conflicts") == "Not landed: Conflicts")
    }

    @Test func archiveCarriesTheChoiceOnlyWhenMade() throws {
        #expect(try !json(SessionArchiveParams(sessionID: Self.session, removeWorktree: true, force: false)).contains("removeFromQueue"))
        #expect(try json(SessionArchiveParams(sessionID: Self.session, removeWorktree: true, force: false, removeFromQueue: true)).contains(
            #""removeFromQueue":true"#))
    }
}
