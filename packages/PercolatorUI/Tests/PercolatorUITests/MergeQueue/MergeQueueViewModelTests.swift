import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

enum MergeQueueFixtures {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p")
    static let at = Date(timeIntervalSince1970: 10_000)
    static let main = MergeQueueDestination(remote: "origin", url: "git@example.com:a/b.git", branch: "main")

    static func session(_ name: String) -> SessionID { SessionID(host: host, local: name) }

    static func entry(
        _ id: String, _ state: QueuedLanding.State = .waiting, held: Bool = false, archives: Bool = false, landedCommit: String? = nil,
        notice: String? = nil, failure: QueuedLanding.Failure? = nil
    ) -> QueuedLanding {
        QueuedLanding(
            id: id, sessionID: session(id), commit: "0123456789abcdef", landedCommit: landedCommit, state: state, awaitsConsent: held,
            archivesSession: archives, submittedAt: at, startedAt: state == .waiting ? nil : at, finishedAt: landedCommit == nil ? nil : at,
            failure: failure, notice: notice)
    }

    static func queue(
        _ entries: [QueuedLanding], pause: MergeQueuePauseInfo? = nil, consented: Bool = true, request: MergeQueueConsentRequest? = nil,
        recent: [QueuedLanding] = []
    ) -> ProjectMergeQueue {
        ProjectMergeQueue(
            projectID: project, pause: pause, consent: consented ? MergeQueueConsent(destination: main, verify: "make", approvedAt: at) : nil,
            request: request, entries: entries, recent: recent)
    }

    static func landing(_ state: QueuedLanding.State = .waiting, held: Bool = false, archives: Bool = false, paused: Bool = false, problem: String? = nil) -> SessionLanding {
        let entry = entry("a", state, held: held, archives: archives)
        let pause = problem.map { MergeQueuePauseInfo(reason: .remote, message: $0, at: at) } ?? (paused ? MergeQueuePauseInfo(reason: .person, message: "", at: at) : nil)
        return SessionLanding(entry, in: queue([entry], pause: pause, request: held ? consent().request : nil))!
    }

    static func consent(verify: String? = "make", isConfigured: Bool = false, landed: String? = nil, replaces: MergeQueueConsent? = nil, asksMethod: Bool = false) -> PendingMergeConsent {
        PendingMergeConsent(projectID: project, projectName: "app", request: MergeQueueConsentRequest(
            id: "r", destination: main, verify: verify, isConfigured: isConfigured, landed: landed, replaces: replaces, asksMethod: asksMethod, sessionID: session("a"),
            requestedAt: at))
    }
}

private typealias F = MergeQueueFixtures

/// #1592: the queue's words and glyphs, the same everywhere.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueWordsTests {
    private static let later = F.at.addingTimeInterval(6 * 60 + 5)

    @Test func theRowSaysWhereItGoesAndWhereItIs() {
        #expect(MergeQueueWords.row(F.landing(), now: Self.later) == "Will land on main · 1st in line")
        #expect(MergeQueueWords.row(F.landing(paused: true), now: Self.later) == "Won't land yet · Queue paused")
        #expect(MergeQueueWords.row(F.landing(.verifying, archives: true), now: Self.later) == "Landing on main · Checking, 6m")
        #expect(MergeQueueWords.row(F.landing(.verifying), now: F.at.addingTimeInterval(59)) == "Landing on main · Checking")
        #expect(MergeQueueWords.row(F.landing(held: true), now: Self.later) == "Needs your approval to land on main")
    }

    /// #1598: nothing to approve yet, a choice to make.
    @Test func aFirstLandingAsksHow() {
        let entry = F.entry("a", held: true)
        let landing = SessionLanding(entry, in: F.queue([entry], consented: false, request: F.consent(asksMethod: true).request))!
        #expect(MergeQueueWords.row(landing, now: Self.later) == "Asks you how to land" && MergeQueueWords.entry(landing, now: Self.later) == "Asks you how to land")
        #expect(MergeQueueWords.line(landing, now: Self.later) == "Choose above how this lands")
    }

    @Test func theSettingsSayHowAndWhenWorkLands() {
        func settings(_ key: ProjectSettingKey, _ entry: ProjectSettingEntry?) -> MergeQueueSettings {
            var project = Project(id: F.project, name: "app", path: "/app", isGitRepository: true)
            project.settings = ProjectSettings(entries: entry.map { [key: $0] } ?? [:])
            return MergeQueueSettings(project: project, queue: nil)
        }
        #expect(MergeQueueWords.method(settings(.landingMethod, nil)).contains("asks you"))
        let methods = LandingMethod.allCases.map { MergeQueueWords.method(settings(.landingMethod, ProjectSettingEntry(shared: .string($0.rawValue)))) }
        #expect(Set(methods).count == 3)
        #expect(MergeQueueWords.moment(settings(.landingWhen, nil)).contains("only when you ask"))
        #expect(MergeQueueWords.moment(settings(.landingWhen, ProjectSettingEntry(shared: .string("finished")))).contains("Choose it here"))
        #expect(MergeQueueWords.moment(settings(.landingWhen, ProjectSettingEntry(inherited: .string("finished")))).contains("without asking"))
    }

    @Test func anEmptyCommandFieldNamesWhatApplies() {
        #expect(MergeQueueWords.verifyPrompt(nil) == "make test")
        #expect(MergeQueueWords.verifyPrompt(MergeQueueConsent(destination: F.main, verify: "scripts/verify.sh", approvedAt: F.at)) == "scripts/verify.sh")
        #expect(MergeQueueWords.verifyPrompt(MergeQueueConsent(destination: F.main, verify: nil, approvedAt: F.at)) == "No checks")
    }

    @Test func theSettingsSayWhatIsUsed() {
        #expect(MergeQueueWords.commands(MergeQueueConsent(destination: F.main, verify: nil, approvedAt: F.at)) == "Lands without checks")
        #expect(MergeQueueWords.commands(MergeQueueConsent(destination: F.main, verify: "make", landed: "deploy", approvedAt: F.at))
            == "Checked with make. After landing: deploy")
        func words(folder: String?, branch: String?) -> String? {
            var project = Project(id: F.project, name: "app", path: "/app", isGitRepository: true)
            var settings = ProjectSettings()
            settings.entries[.mergeQueueVerify] = folder.map { ProjectSettingEntry(shared: .string($0)) }
            project.settings = settings
            var queue = F.queue([])
            queue.shared = MergeQueueCommands(verify: branch)
            return MergeQueueSettings(project: project, queue: queue).branchDifference(.mergeQueueVerify).map(MergeQueueWords.difference)
        }
        #expect(words(folder: "new", branch: "old") == "The shared value applies once it’s on main, which now has: old")
        #expect(words(folder: "new", branch: nil) == "The shared value applies once it’s on main.")
        #expect(words(folder: nil, branch: "old") == "main still shares: old")
        #expect(words(folder: "same", branch: "same") == nil)
    }

    @Test func theLineSaysTheOutcomeFirst() {
        #expect(MergeQueueWords.line(F.landing(.rebasing), now: Self.later) == "Landing on main · Rebasing, 6m")
        #expect(MergeQueueWords.line(F.landing(.pushing, archives: true), now: F.at) == "Landing on main · Pushing · Archives when landed")
        #expect(MergeQueueWords.line(F.landing(held: true), now: F.at) == "Approve above to land this on main")
        #expect(MergeQueueWords.line(F.landing(problem: "main fails its own checks"), now: F.at)
            == "Won't land yet · Queue paused: main fails its own checks")
        #expect(MergeQueueWords.line(F.landing(problem: ""), now: F.at) == "Won't land yet · Queue paused")
    }

    /// A push whose answer never came stays `pushing` while the queue stands still: it may have landed.
    @Test func aPausedPushSaysSoAndCountsNoTime() {
        let stuck = F.landing(.pushing, problem: "The push stalled")
        #expect(MergeQueueWords.row(stuck, now: Self.later) == "Push not confirmed · Queue paused: The push stalled")
        #expect(MergeQueueWords.line(stuck, now: Self.later) == MergeQueueWords.row(stuck, now: Self.later))
        #expect(stuck.glyph == .mergeQueued && !stuck.canRemove)
    }

    @Test func aQueueWithoutATargetNamesNone() throws {
        for (state, words) in [(QueuedLanding.State.waiting, "Will land · 1st in line"), (.rebasing, "Landing · Rebasing"), (.verifying, "Landing · Checking"), (.pushing, "Landing · Pushing")] {
            let entry = F.entry("a", state)
            let landing = try #require(SessionLanding(entry, in: F.queue([entry], consented: false)))
            #expect(MergeQueueWords.line(landing, now: F.at) == words)
        }
        let held = F.entry("a", held: true)
        let landing = try #require(SessionLanding(held, in: F.queue([held], consented: false)))
        #expect(MergeQueueWords.line(landing, now: F.at) == "Won't land yet", "there is no card to approve on")
        #expect(MergeQueueWords.row(landing, now: F.at) == "Won't land yet" && MergeQueueWords.entry(landing, now: F.at) == "Won't land yet")
        #expect(AgentNoticeCard.landing(landing, now: F.at).severity == .info && landing.glyph == .mergeQueued)
    }

    @Test func theProjectPageSaysItShort() {
        let states: [QueuedLanding.State] = [.waiting, .rebasing, .verifying, .pushing]
        #expect(states.map { MergeQueueWords.entry(F.landing($0), now: Self.later) } == ["1st", "Rebasing · 6m", "Checking · 6m", "Pushing · 6m"])
        #expect(MergeQueueWords.entry(F.landing(held: true), now: Self.later) == "Needs your approval")
        #expect(MergeQueueWords.returned(nil) == "Came back" && MergeQueueWords.returned(.init(kind: .verify, message: "It failed")) == "Came back: It failed")
    }

    @Test func logPartsHaveHeadingsAndAnUnknownOneItsName() {
        #expect(["setup", "verify", "push", "landed", "other"].map(MergeQueueWords.logPart) == ["Setup", "Checks", "Push", "After landing", "other"])
    }

    /// Only a row without news, a wait or a turn shows the queue; there it goes before builds.
    @Test func theRowsGlyphYieldsToNewsAndWork() {
        let running = F.landing(.verifying), waiting = F.landing()
        for glyph in SidebarModel.GlyphState.allCases {
            let yields = [.idle, .background, .done].contains(glyph)
            #expect(SidebarRowContent(name: "a", glyph: glyph, landing: running).displayGlyph == (yields ? .merging : glyph), "\(glyph)")
            #expect(SidebarRowContent(name: "a", glyph: glyph, landing: waiting).displayGlyph == (yields ? .mergeQueued : glyph), "\(glyph)")
        }
        #expect(SidebarRowContent(name: "a", glyph: .idle, landing: F.landing(held: true)).displayGlyph == .waitingApproval)
    }

    @Test func theRowsTooltipAndLabelCarryTheQueueInEveryState() throws {
        for glyph in [SidebarModel.GlyphState.idle, .working, .done] {
            let content = SidebarRowContent(name: "a", glyph: glyph, outcomeSummary: "Fixed it", landing: F.landing(.verifying))
            let help = try #require(SidebarRowText.help(content, now: Self.later))
            #expect(help.contains("Landing on main · Checking, 6m"))
            #expect(help.contains("Fixed it") == (glyph == .working), "the report waits for the landing: \(glyph)")
            #expect(SidebarRowText.accessibilityLabel(content, provider: nil, now: Self.later).contains("Landing on main · Checking, 6m"))
        }
        // The approval is said once, in the queue's words.
        let held = SidebarRowContent(name: "a", glyph: .waitingApproval, landing: F.landing(held: true))
        #expect(SidebarRowText.help(held, now: Self.later) == "Needs your approval to land on main")
        #expect(SidebarRowText.accessibilityLabel(held, provider: nil, now: Self.later) == "a, Needs your approval to land on main")
        #expect(ElapsedSchedule(SidebarRowContent(name: "a", glyph: .idle, landing: F.landing(.verifying))).hasSlot)
        #expect(!ElapsedSchedule(SidebarRowContent(name: "a", glyph: .idle, landing: F.landing())).hasSlot)
    }

    @Test func landingIsGreenAndRingedWhereColourDoesntTell() {
        let plain = StatusGlyphStyle(state: .merging, ringsLanding: false), ringed = StatusGlyphStyle(state: .merging, ringsLanding: true)
        let queued = StatusGlyphStyle(state: .mergeQueued, ringsLanding: true)
        #expect(plain.shape == .symbol(LandingGlyph.symbol) && plain.tone == .green)
        #expect(ringed.shape == .ringed(LandingGlyph.symbol) && ringed.tone == .green)
        #expect(queued.shape == .symbol(LandingGlyph.symbol) && queued.tone == .gray)
        #expect(LandingGlyph.isRinged(differentiateWithoutColor: true))
        #expect(LandingGlyph.isRinged(differentiateWithoutColor: false) == LandingGlyph.alwaysRinged)
    }
}

/// #1605: the project page says how far behind the folder is and why.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueFolderRowTests {
    private func row(_ status: ProjectFolderStatus?, consented: Bool = true) -> MergeQueueSectionModel.Folder? {
        var queue = F.queue([], consented: consented)
        queue.folder = status
        return MergeQueueSectionModel(queue: queue, sessionName: { _ in nil })?.folder
    }

    @Test func itShowsOnlyWhatNeedsSaying() throws {
        #expect(row(nil) == nil && row(ProjectFolderStatus(behind: 0)) == nil && row(ProjectFolderStatus(behind: 1), consented: false) == nil)
        let behind = try #require(row(ProjectFolderStatus(behind: 252, reason: .uncommitted)))
        #expect(behind.title == "The project folder is 252 commits behind main." && behind.details == ["It has uncommitted changes."])
        #expect(behind.isBehind && !behind.isInUse && !behind.isProblem)
        #expect(row(ProjectFolderStatus(behind: 1, reason: .inUse, detail: "A build"))?.isInUse == true)
        let hook = try #require(row(ProjectFolderStatus(behind: 0, hookFailure: "The post-merge hook failed")))
        #expect(!hook.isBehind && hook.isProblem && hook.details == ["The post-merge hook failed"])
    }

    @Test func eachReasonHasItsWords() {
        func words(_ reason: ProjectFolderStatus.Reason?, _ detail: String? = nil) -> String? {
            MergeQueueWords.folderReason(ProjectFolderStatus(behind: 1, reason: reason, detail: detail), branch: "main")
        }
        #expect(words(.off) == "Updating it after a landing is turned off.")
        #expect(words(.inUse, "A build") == "A build is still running. The folder updates after that.")
        #expect(words(.inUse) == "Something is still running there. The folder updates after that.")
        #expect(words(.otherBranch, "mine") == "It’s on mine." && words(.otherBranch) == "It isn’t on a branch.")
        #expect(words(.ownCommits) == "It has commits that aren’t on main.")
        #expect(words(.operation, "merge") == "A merge is under way there." && words(.operation) == "Another git command is running there.")
        #expect(words(.fileInTheWay, "a.txt") == "a.txt isn’t tracked, and main has a file there.")
        #expect(words(.fileInTheWay) == "A file there isn’t tracked, and main has one of its own.")
        #expect(words(.failed, "no") == "no" && words(.failed) == "The update failed.")
        #expect(words(.unknown) == nil && words(nil) == nil)
        #expect(MergeQueueWords.folder(behind: 1, branch: "main") == "The project folder is 1 commit behind main.")
        #expect(MergeQueueWords.folder(behind: 0, branch: "main") == "The project folder is up to date.")
    }
}

/// #1592: the line above the composer.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueNoticeTests {
    private func choices(_ landing: SessionLanding) -> [String]? {
        AgentNoticeCard.landing(landing, now: F.at).actions.first { $0.id == AgentNoticeCard.landingMenu }?.choices?.map(\.id)
    }

    @Test func itOffersOnlyWhatApplies() {
        let waiting = AgentNoticeCard.landing(F.landing(), now: F.at)
        #expect(waiting.actions.map(\.id) == [AgentNoticeCard.landingMenu] && waiting.symbolTint == .secondary && !waiting.isEvent)
        let verifying = AgentNoticeCard.landing(F.landing(.verifying), now: F.at)
        #expect(verifying.actions.map(\.id) == [AgentNoticeCard.landingLog, AgentNoticeCard.landingMenu] && verifying.symbolTint == .success)
        #expect(choices(F.landing()) == [AgentNoticeCard.removeLanding])
        #expect(choices(F.landing(archives: true)) == [AgentNoticeCard.keepSession, AgentNoticeCard.removeLanding])
        #expect(choices(F.landing(.pushing, archives: true)) == [AgentNoticeCard.keepSession])
        #expect(choices(F.landing(.pushing)) == nil, "no empty menu")
    }

    /// #1604: orange only where the person must act, with the way to the queue instead of the log.
    @Test func aStandingQueueLeadsToItsPage() {
        func notice(_ landing: SessionLanding, offersQueue: Bool = true) -> Notice { AgentNoticeCard.landing(landing, offersQueue: offersQueue, now: F.at) }
        let ids = [AgentNoticeCard.showQueue, AgentNoticeCard.landingMenu]
        let person = notice(F.landing(paused: true)), problem = notice(F.landing(.verifying, problem: "No remote"))
        #expect(person.actions.map(\.id) == ids && person.severity == .info && person.symbolTint == .secondary)
        #expect(problem.actions.map(\.id) == ids && problem.severity == .warning && problem.symbol == nil && problem.symbolTint == nil)
        #expect(notice(F.landing(.verifying, problem: "No remote"), offersQueue: false).actions.first?.id == AgentNoticeCard.landingLog)
        let asks = notice(F.landing(held: true))
        #expect(asks.severity == .warning && asks.symbol == "exclamationmark.circle.fill" && asks.actions.map(\.id) == [AgentNoticeCard.landingMenu])
        #expect([person, problem, asks].allSatisfy { $0.symbolLabel == "Merge queue" })
        #expect(person.actions.last?.notes == MergeQueueWords.keepWorking)
    }

    @Test func aConsentIsShownOnlyWhereItCanBeAnswered() {
        #expect(AgentMergeQueue(consent: F.consent()).shownConsent == nil)
        #expect(AgentMergeQueue(consent: F.consent(), onAnswer: { _, _ in }).shownConsent == F.consent())
    }
}

/// #1592: the first submission's card approves exactly what it shows.
@MainActor @Suite(.timeLimit(.minutes(1))) struct MergeQueueConsentModelTests {
    private final class Sent { var answers: [MergeConsentAnswer] = []; var failure: (any Error)? }

    private func model(_ pending: PendingMergeConsent, _ sent: Sent, armed: Bool = true, drafts: MergeConsentDrafts = MergeConsentDrafts()) -> MergeQueueConsentModel {
        let model = MergeQueueConsentModel(pending: pending, drafts: drafts) { asked, answer in
            #expect(asked == pending)
            sent.answers.append(answer)
            if let failure = sent.failure { throw failure }
        }
        if armed { model.arm() }
        return model
    }

    @Test func nothingIsSentBeforeItIsArmed() async {
        let sent = Sent()
        let model = model(F.consent(), sent, armed: false)
        for choice in [MergeQueueConsentModel.Choice.allow, .landWithoutChecks, .notNow] { await model.answer(choice) }
        #expect(sent.answers.isEmpty && !model.canAllow)
    }

    @Test func theCommandGoesAsThePersonLeftIt() async {
        let sent = Sent()
        let model = model(F.consent(), sent)
        model.verify = "make all"
        await model.answer(.allow)
        await model.answer(.landWithoutChecks)
        await model.answer(.notNow)
        #expect(sent.answers == [.allow(verify: "make all"), .allow(verify: nil), .decline])
    }

    /// The card is made anew when another session was shown meanwhile.
    @Test func anEditSurvivesTheCard() async {
        let sent = Sent(), drafts = MergeConsentDrafts()
        model(F.consent(), sent, drafts: drafts).verify = "make all"
        let again = model(F.consent(), sent, drafts: drafts)
        #expect(again.verify == "make all")
        await again.answer(.allow)
        #expect(sent.answers == [.allow(verify: "make all")])
    }

    /// Blank is no command: landing without checks takes its own button.
    @Test func aBlankCommandCantBeAllowed() async {
        let sent = Sent()
        let model = model(F.consent(verify: nil), sent)
        #expect(!model.canAllow && model.canAct)
        model.verify = " \n"
        await model.answer(.allow)
        #expect(sent.answers.isEmpty)
    }

    @Test func aConfiguredCommandIsNeitherEditedNorSkipped() async {
        let sent = Sent()
        let model = model(F.consent(isConfigured: true), sent)
        #expect(!model.canEdit && model.commandNote.contains("project's settings"))
        model.verify = "other"
        await model.answer(.landWithoutChecks)
        await model.answer(.allow)
        #expect(sent.answers == [.allow(verify: "make")])
    }

    /// #1598: how work lands goes with the answer, and the queue's part only with the queue.
    @Test func itAsksHowWorkLands() async {
        let sent = Sent(), drafts = MergeConsentDrafts()
        let model = model(F.consent(verify: nil, asksMethod: true), sent, drafts: drafts)
        #expect(model.title == "How should work land in app?" && model.eyebrow == "Landing" && model.method == .queue && !model.shares)
        #expect(!model.canAllow && model.offersWithoutChecks, "the queue still needs a command or a word")
        await model.answer(.landWithoutChecks)
        model.verify = "make"
        await model.answer(.allow)
        model.method = .pullRequest
        #expect(model.canAllow && !model.usesQueue && !model.offersWithoutChecks)
        await model.answer(.landWithoutChecks)
        model.shares = true
        #expect(model.sharesNote.contains(".percolator.json"))
        await model.answer(.allow)
        model.method = .leave
        // Drawn again elsewhere: as they left it.
        let again = self.model(F.consent(verify: nil, asksMethod: true), sent, drafts: drafts)
        #expect(again.method == .leave && again.shares && again.verify == "make")
        await again.answer(.allow)
        #expect(sent.answers == [
            .allow(verify: nil, method: .queue), .allow(verify: "make", method: .queue), .allow(verify: nil, method: .pullRequest, shares: true),
            .allow(verify: nil, method: .leave, shares: true),
        ])
    }

    @Test func aCardThatDoesntAskNamesNoMethod() async {
        let sent = Sent()
        let model = model(F.consent(), sent)
        (model.method, model.shares) = (.leave, true)
        #expect(model.method == .queue && !model.shares && model.usesQueue)
        await model.answer(.allow)
        #expect(sent.answers == [.allow(verify: "make")])
    }

    @Test func anOutdatedRequestStaysUnanswerable() async {
        let sent = Sent()
        sent.failure = ProtocolError(code: .notFound, message: "x")
        let model = model(F.consent(), sent)
        await model.answer(.allow)
        #expect(model.isOutdated && !model.canAct && model.notice != nil)
        await model.answer(.allow)
        #expect(sent.answers.count == 1)
    }

    @Test func refusalsAndLostLinksAreTold() async {
        let sent = Sent()
        let refused = model(F.consent(), sent)
        sent.failure = ProtocolError(code: .personRequired, message: "x")
        await refused.answer(.allow)
        #expect(refused.notThePerson && !refused.canAct && refused.notice == PersonVerification.refusal)
        let lost = model(F.consent(), sent)
        sent.failure = ClientError.connectionClosed
        await lost.answer(.allow)
        #expect(lost.answerFailed && lost.canAct && lost.notice != nil)
        sent.failure = nil
        await lost.answer(.allow)
        #expect(!lost.answerFailed && lost.notice == nil)
        sent.failure = ProtocolError(code: .invalidRequest, message: "Trust it first")
        await lost.answer(.allow)
        #expect(lost.notice == "Trust it first" && lost.canAct, "the daemon says why")
    }

    /// #1600: the branch's command after landing is part of what is approved.
    @Test func itShowsWhatRunsAfterLanding() {
        #expect(model(F.consent(), Sent()).landed == nil)
        let old = MergeQueueConsent(destination: F.main, verify: nil, landed: "old", approvedAt: F.at)
        let shown = model(F.consent(landed: "deploy", replaces: old), Sent())
        #expect(shown.landed == "deploy" && shown.landedNote.hasPrefix("From main's shared settings."))
        #expect(shown.previousLanded == "Before: old" && shown.previousVerify == "Before: no checks" && shown.previousTarget == nil)
        let first = MergeQueueConsent(destination: F.main, verify: "make", approvedAt: F.at)
        let added = model(F.consent(landed: "deploy", replaces: first), Sent())
        #expect(added.previousLanded == "Before: nothing" && added.previousVerify == nil, "only what changes")
        let dropped = model(F.consent(replaces: MergeQueueConsent(destination: F.main, verify: "make", landed: "deploy", approvedAt: F.at)), Sent())
        #expect(dropped.landed == nil && dropped.dropsLanded && dropped.previousLanded == "Before: deploy")
        #expect(!shown.dropsLanded && !model(F.consent(replaces: first), Sent()).dropsLanded)
    }

    @Test func itSaysWhereAndWhatItReplaces() {
        let first = model(F.consent(), Sent())
        #expect(first.title == "Let Percolator land work in app?" && first.previousVerify == nil && first.previousTarget == nil)
        #expect(first.target == "main on origin" && first.targetURL == F.main.url && first.explanation.contains("without asking again"))
        let old = MergeQueueConsent(destination: F.main, verify: "old", approvedAt: F.at)
        let changed = model(F.consent(replaces: old), Sent())
        var behind = F.consent()
        behind.isBehindAnother = true
        #expect(first.scope == nil && model(behind, Sent()).scope?.hasPrefix("Another session asked first") == true)
        #expect(changed.title == "Change how Percolator lands work in app?")
        #expect(changed.previousVerify == "Before: old" && changed.previousTarget == nil)
        let elsewhere = MergeQueueDestination(remote: "origin", url: "git@example.com:a/c.git", branch: "main")
        let moved = model(F.consent(replaces: MergeQueueConsent(destination: elsewhere, verify: "make", approvedAt: F.at)), Sent())
        #expect(moved.previousTarget == "Before: main on origin (git@example.com:a/c.git)" && moved.previousVerify == nil)
        #expect(MergeQueueConsentModel(pending: F.consent(), hostName: "Studio", drafts: MergeConsentDrafts()) { _, _ in }.eyebrow == "Merge queue · Studio")
    }
}

/// #1592: a landing's output, read again while it runs.
@MainActor @Suite(.timeLimit(.minutes(1))) struct MergeQueueLogModelTests {
    private final class Source { var parts: [MergeQueueLog.Part] = []; var running = true; var failure: (any Error)?; var reads = 0 }
    private let request = MergeQueueLogRequest(project: F.project, entry: "a", title: "a")

    private func model(_ source: Source, clock: ManualClock) -> MergeQueueLogModel {
        MergeQueueLogModel(request: request, clock: clock, next: { source.running ? MergeQueueLogModel.interval : nil }) {
            source.reads += 1
            if let failure = source.failure { throw failure }
            return MergeQueueLog(parts: source.parts)
        }
    }

    @Test func itFollowsARunAndReadsOnceMoreAfterIt() async {
        let source = Source(), clock = ManualClock()
        source.parts = [.init(name: "setup", text: "a\nb")]
        let model = model(source, clock: clock)
        let task = Task { await model.follow() }
        #expect(await waitUntil { model.shown?.lines == ["a", "b"] && clock.sleeperCount == 1 })
        source.parts.append(.init(name: "verify", text: "c", isCut: true))
        source.running = false
        clock.advance(by: MergeQueueLogModel.interval)
        await task.value
        #expect(source.reads == 2 && model.shown?.name == "verify" && model.shown?.isCut == true)
        model.picked = "setup"
        #expect(model.shown?.name == "setup")
        model.picked = "gone"
        #expect(model.shown?.name == "verify")
    }

    /// `mergeQueue.landed` runs after the entry left the queue.
    @Test func aLandingIsFollowedUntilNothingMoreCanCome() {
        func next(_ entries: [QueuedLanding], _ recent: [QueuedLanding] = []) -> Duration? {
            MergeQueueLogModel.next(request, in: F.queue(entries, recent: recent))
        }
        #expect(next([F.entry("a", .verifying)]) == MergeQueueLogModel.interval && next([F.entry("a")]) == nil)
        #expect(next([], [F.entry("a", .landed)]) == MergeQueueLogModel.landedInterval)
        #expect(next([], [F.entry("a", .returned)]) == nil && MergeQueueLogModel.next(request, in: nil) == nil)
        #expect(MergeQueueLogModel.next(MergeQueueLogRequest(project: F.project, entry: nil, title: "main"), in: F.queue([])) == nil)
    }

    /// New output is added at the end, so a selection stays, also once the log lost its beginning.
    @Test func newOutputIsAppended() throws {
        func part(_ text: String, cut: Bool = false, after old: MergeQueueLogModel.Part? = nil) -> MergeQueueLogModel.Part {
            MergeQueueLogModel.Part(MergeQueueLog.Part(name: "verify", text: text, isCut: cut), after: old)
        }
        func edit(_ old: MergeQueueLogModel.Part, _ new: MergeQueueLogModel.Part) -> SlotOutputEdit {
            SlotOutputEdit.make(old: old.lines, oldFirst: old.firstLineNumber, new: new.lines, newFirst: new.firstLineNumber)
        }
        let one = part("a\nb\n"), two = part("a\nb\nc\n", after: one)
        #expect(one.lines == ["a", "b"] && edit(one, two) == .splice(drop: 0, append: "\nc"))
        let cut = part("tail of a\nb\nc\nd\n", cut: true, after: two)
        #expect(cut.lines == ["b", "c", "d"] && cut.firstLineNumber == 1 && edit(two, cut) == .splice(drop: 2, append: "\nd"))
        let other = part("x\ny\n", after: cut)
        #expect(edit(cut, other) == .replace("x\ny"))
        #expect(part("", after: one).firstLineNumber == 2)
    }

    @Test func aFailedReadShowsUnlessSomethingWasRead() async {
        let source = Source(), clock = ManualClock()
        source.running = false
        source.failure = ProtocolError(code: .notFound, message: "No output")
        let model = model(source, clock: clock)
        await model.follow()
        #expect(model.error != nil && model.parts == nil)
        source.failure = nil
        source.parts = [.init(name: "verify", text: "x")]
        await model.follow()
        #expect(model.error == nil)
        source.failure = ClientError.connectionClosed
        await model.follow()
        #expect(model.error == nil && model.shown?.lines == ["x"])
    }

    @Test func aLogIsToldApartByWhatItShows() {
        #expect(request.id != MergeQueueLogRequest(project: F.project, entry: nil, title: "main").id)
    }
}

/// #1592: the project page's sections.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueSectionModelTests {
    private func model(_ queue: ProjectMergeQueue) throws -> MergeQueueSectionModel {
        try #require(MergeQueueSectionModel(queue: queue) { $0 == F.session("gone") ? nil : "name of \($0.local)" })
    }

    private func pause(_ reason: MergeQueuePauseInfo.Reason, output: String? = nil) -> MergeQueuePauseInfo {
        MergeQueuePauseInfo(reason: reason, message: "main fails its checks", output: output, at: F.at)
    }

    @Test func itIsHiddenUntilFirstUsed() {
        #expect(!MergeQueueSectionModel.shows(nil) && !MergeQueueSectionModel.shows(F.queue([], consented: false)))
        #expect(MergeQueueSectionModel.shows(F.queue([])) && MergeQueueSectionModel.shows(F.queue([], consented: false, request: F.consent().request)))
        #expect(MergeQueueSectionModel(queue: nil) { _ in nil } == nil)
    }

    @Test func itListsTheQueueInOrderAndWhatLeftIt() throws {
        let recent = [
            F.entry("l", .landed, landedCommit: "abcdef0123456", notice: "Deploy failed"), F.entry("x", .removed),
            F.entry("r", .returned, failure: .init(kind: .verify, message: "The checks failed (exit 1)")), F.entry("gone", .landed),
        ]
        let model = try model(F.queue([F.entry("a", .verifying), F.entry("gone")], recent: recent))
        #expect(model.entries.map(\.name) == ["name of a", "Removed session"] && model.pause == nil)
        #expect(model.recent.map(\.commit) == ["abcdef012", "012345678", "012345678"])
        #expect(model.recent.map(\.notice) == ["Deploy failed", nil, nil] && model.recent[2].name == "Removed session")
        #expect(model.recent.map(\.failure) == [nil, "Came back: The checks failed (exit 1)", nil])
        #expect(model.recent.map { $0.log?.entry } == ["l", "r", "gone"])
    }

    @Test func aPauseSaysWhyHowManyWaitAndWhichLog() throws {
        let tried = F.entry("a", .waiting), entries = [tried, F.entry("h", held: true)]
        let person = try #require(try model(F.queue(entries, pause: pause(.person))).pause)
        #expect(person.title == "Paused" && !person.isProblem && person.log == nil && person.waiting == "1 session is waiting.")
        let target = try #require(try model(F.queue(entries, pause: pause(.target))).pause)
        #expect(target.title == "Paused: main fails its checks" && target.isProblem)
        #expect(target.log == MergeQueueLogRequest(project: F.project, entry: nil, title: "main"))
        let remote = try #require(try model(F.queue(entries, pause: pause(.remote, output: "denied"))).pause)
        #expect(remote.log == nil && remote.output == "denied")
        var started = tried
        started.startedAt = F.at
        // Started, but stopped at the remote: git's words are in no log.
        let unread = try #require(try model(F.queue([started], pause: pause(.remote, output: "denied"))).pause)
        #expect(unread.log == nil && unread.output == "denied")
        let couldNotRun = try #require(try model(F.queue([started], pause: pause(.couldNotRun, output: "busy"))).pause)
        #expect(couldNotRun.log?.entry == "a")
        let moved = try #require(try model(F.queue([started, F.entry("b")], pause: pause(.moved))).pause)
        #expect(moved.log == MergeQueueLogRequest(project: F.project, entry: "a", title: "name of a") && moved.waiting == "2 sessions are waiting.")
        #expect(try #require(try model(F.queue([], pause: pause(.settings))).pause).waiting == nil)
    }
}
