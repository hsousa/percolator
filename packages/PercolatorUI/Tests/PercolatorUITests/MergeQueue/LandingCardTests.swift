import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

enum LandingFixtures {
    static let at = Date(timeIntervalSince1970: 10_000)
    typealias Step = LandingSummary.Step

    static func summary(
        _ state: QueuedLanding.State?, entry: String? = "a", steps: [Step] = [], builds: [LandingSummary.Build] = [], commits: Int = 1, titles: Int? = nil,
        newCommits: Int? = nil, wait: Double? = nil, failure: String? = nil, notice: String? = nil, branch: String? = "main"
    ) -> LandingSummary {
        LandingSummary(
            projectID: MergeQueueFixtures.project, entryID: entry, state: state, branch: branch, commit: "0123456789abcdef", base: "fedcba9876543210",
            steps: steps, builds: builds, commits: (0 ..< (titles ?? commits)).map { .init(id: "\($0)23456789abc", title: "commit \($0)") }, commitCount: commits,
            newCommitCount: newCommits, waitSeconds: wait, failure: failure.map { .init(kind: .verify, message: $0) }, notice: notice)
    }

    static func step(_ kind: Step.Kind, _ state: Step.State = .passed, seconds: Double? = 2, command: String? = nil, skip: Step.Skip? = nil) -> Step {
        Step(kind: kind, state: state, command: command, startedAt: at, seconds: state == .running ? nil : seconds, skip: skip)
    }

    static let landed = summary(
        .landed, steps: [step(.rebase), step(.checks, seconds: 1_150), step(.push)],
        builds: [.init(id: "j", step: .checks, label: "swift test", state: .passed)], commits: 7, titles: 3, wait: 245)
}

private typealias F = LandingFixtures

/// #1607: what the transcript says about work the merge queue finished with.
@Suite(.timeLimit(.minutes(1))) struct LandingCardTests {
    private func lines(_ summary: LandingSummary) -> [String]? { LandingCard(summary)?.lines.map(\.text) }

    @Test func aLandedCardNamesItsCommitsAndTimes() throws {
        let card = try #require(LandingCard(F.landed))
        #expect(card.title == "Landed on main" && card.commit == "012345678" && card.kind == .landed && card.hasDetails)
        #expect(card.lines.map(\.text) == ["commit 0", "commit 1", "commit 2", "and 4 more commits", "Waited 4 min · checked in 19 min · 1 build"])
        #expect(card.accessibilityLabel.hasPrefix("Landed on main, 012345678, commit 0"))
        #expect(lines(F.summary(.landed, commits: 4, titles: 4))?.last == "and 1 more commit")
        #expect(LandingCard(F.summary(.landed, branch: nil))?.title == "Landed")
    }

    @Test func skippedChecksSayWhy() {
        func last(_ skip: LandingSummary.Step.Skip?) -> String? {
            lines(F.summary(.landed, steps: [F.step(.checks, .skipped, skip: skip)], wait: 59))?.last
        }
        #expect(last(.passedBefore) == "Checks skipped: this work had already passed")
        #expect(last(.verifiedByAgent) == "Checks skipped: the agent had already run them")
        #expect(last(.noChecks) == "This project has no checks" && last(.unknown) == "Checks skipped" && last(nil) == "Checks skipped")
    }

    @Test func aReturnedCardLeadsWithTheReason() throws {
        let build = LandingSummary.Build(id: "j", step: .checks, label: "swift test UI", state: .failed, seconds: 384)
        let failed = F.summary(.returned, steps: [F.step(.checks, .failed)], builds: [build], commits: 2, failure: "The checks failed (exit 1)")
        let card = try #require(LandingCard(failed))
        #expect(card.title == "Came back from the merge queue" && card.kind == .returned && card.tint == .waiting)
        #expect(card.lines.map(\.text) == [
            "The checks failed (exit 1)", "Last build that failed: swift test UI, after 6 min", "2 commits · checked on main at fedcba987",
        ])
        var untimed = failed
        untimed.builds[0].seconds = nil
        untimed.branch = nil
        #expect(lines(untimed)?.suffix(2) == ["Last build that failed: swift test UI", "2 commits · checked"])
        #expect(lines(F.summary(.returned, steps: [F.step(.rebase, .failed)], failure: "Conflicts with main in a.swift"))
            == ["Conflicts with main in a.swift", "1 commit · nothing was checked"])
        func skipped(_ skip: LandingSummary.Step.Skip) -> String? { lines(F.summary(.returned, steps: [F.step(.checks, .skipped, skip: skip)]))?.last }
        #expect(skipped(.passedBefore) == "1 commit · checks skipped: this work had already passed", "it was checked")
        #expect(skipped(.noChecks) == "1 commit · nothing was checked")
    }

    /// The person said no: nothing ran, so nothing opens.
    @Test func nothingRanNothingToOpen() {
        #expect(LandingCard(F.summary(.returned, commits: 0, failure: "Not now"))?.hasDetails == false)
        #expect(lines(F.summary(.returned, commits: 0)) == ["nothing was checked"])
    }

    @Test func whatFailedAfterLandingIsACardOfItsOwn() throws {
        let card = try #require(LandingCard(F.summary(.landed, steps: [F.step(.landed, .failed)], notice: "The command failed")))
        #expect(card.kind == .after && card.title == "After landing" && card.lines.map(\.text) == ["The command failed", "The work stays landed."])
        #expect(Set([card.symbol, try #require(LandingCard(F.landed)).symbol, try #require(LandingCard(F.summary(.returned))).symbol]).count == 3)
    }

    @Test func aStateWithoutACardKeepsTheNoticesText() {
        #expect([QueuedLanding.State.waiting, .rebasing, .verifying, .pushing, .removed, nil].allSatisfy { LandingCard(F.summary($0)) == nil })
    }

    @Test func timesReadShort() {
        #expect([-1e300, -3, 34, 60, 3_600, 3_900, .infinity].map(LandingWords.duration) == ["0 s", "0 s", "34 s", "1 min", "1 h", "1 h 5 min", ""])
    }

    // MARK: Drawn

    private static func notice(_ summary: LandingSummary) -> AgentNotice { AgentNotice(level: .info, text: "old words", landing: summary) }

    private static func layout(_ summary: LandingSummary, width: Double = 700, style: TranscriptStyle = .mac, version: Int = 1) -> RowLayout {
        var context = TranscriptLayoutContext(width: width, bodySize: 15, linkingFiles: false)
        context.style = style
        return TranscriptLayoutBuilder.layout(
            .agentNotice(id: "n", notice(summary)), version: version, context: context, pieces: TranscriptPieceCache(), markdown: MarkdownBlockCache(countLimit: 5))
    }

    private static func details(_ layout: RowLayout) -> CGRect? {
        TranscriptCellPlacement.make(layout, expansion: [:], width: layout.context.width, actions: .init(openLanding: true)).landing?.rect
    }

    @Test(arguments: [TranscriptStyle.mac, .touch], [280.0, 700]) func theCardHoldsItsPartsInsideItsFrame(style: TranscriptStyle, width: Double) throws {
        let layout = Self.layout(F.landed, width: width, style: style)
        let box = try #require(TranscriptCellPlacement.cardFrame(layout)).rect
        #expect(box.width <= width && box.height == layout.height)
        #expect(layout.regions.map(\.id) == ["landing-card-landed"])
        let button = try #require(Self.details(layout))
        #expect(button.maxY <= box.maxY)
        if style.requestCard.minHitTarget > 0 { #expect(button.height == 44 && abs(button.width - (box.width - 2 * CardFrame(context: layout.context).padding)) < 0.01) }
    }

    /// #1632: beside Details, trailing, inside the card; only on the row that offers it.
    @Test(arguments: [TranscriptStyle.mac, .touch], [280.0, 700]) func archiveSitsBesideDetails(style: TranscriptStyle, width: Double) throws {
        func placed(_ summary: LandingSummary, row: String? = "n", opens: Bool = true) -> TranscriptCellPlacement {
            let layout = Self.layout(summary, width: width, style: style)
            return TranscriptCellPlacement.make(layout, expansion: [:], width: width, actions: .init(openLanding: opens, archivesLanding: row))
        }
        let full = try #require(placed(F.landed, row: nil).landing?.rect)
        let both = placed(F.landed)
        let details = try #require(both.landing?.rect), archive = try #require(both.archive)
        #expect(archive.isProminent && details.minX == full.minX && details.maxX < archive.rect.minX && abs(archive.rect.maxX - full.maxX) < 0.01)
        #expect(archive.rect.height == full.height && archive.rect.width > details.width)
        #expect(placed(F.landed, row: "other").archive == nil && placed(F.landed, row: "other").landing?.rect == full)
        #expect(placed(F.landed, opens: false).archive?.rect == full)
        #expect(placed(F.summary(.landed, steps: [F.step(.landed, .failed)], notice: "The command failed")).archive?.isProminent == false)
    }

    @MainActor @Test func workInTheQueueOffersNoArchive() {
        #expect(AgentMergeQueue(onArchive: {}).archiveLanded != nil && AgentMergeQueue().archiveLanded == nil)
        let entry = QueuedLanding(id: "e", sessionID: SessionID(host: MergeQueueFixtures.project.host, local: "s"), commit: "c", state: .verifying, submittedAt: F.at)
        let landing = SessionLanding(entry, in: ProjectMergeQueue(projectID: MergeQueueFixtures.project, entries: [entry]))
        #expect(landing != nil && AgentMergeQueue(landing: landing, onArchive: {}).archiveLanded == nil)
    }

    @Test func aCardWithoutDetailsReservesNoRoom() {
        let bare = Self.layout(F.summary(.returned, failure: "Not now")), full = Self.layout(F.summary(.returned, steps: [F.step(.rebase)], failure: "Not now"))
        #expect(Self.details(bare) == nil && bare.height < full.height)
    }

    @Test func anUnknownStateDrawsTheLine() {
        #expect(Self.layout(F.summary(.waiting)).regions.map(\.id) == ["agent-notice"])
    }

    #if os(macOS)
    @MainActor @Test func detailsOpensTheLanding() throws {
        let layout = Self.layout(F.landed)
        let cell = TranscriptDrawnCell(frame: CGRect(x: 0, y: 0, width: 760, height: layout.height))
        cell.show(layout, expansion: [:])
        #expect(cell.landingButton?.isHidden ?? true, "the surface opens none")
        var opened: [LandingSummary] = []
        cell.openLanding = { opened.append($0) }
        let button = try #require(cell.landingButton)
        #expect(!button.isHidden && button.accessibilityIdentifier() == "landing-details")
        let centre = CGPoint(x: button.frame.midX, y: button.frame.midY)
        #expect(cell.press(at: centre) == .landing && cell.click(at: centre) && opened == [F.landed])
        cell.show(Self.layout(F.summary(.waiting), version: 2), expansion: [:])
        #expect(button.isHidden && !cell.click(at: centre))
    }

    @MainActor @Test func archiveArchivesFromItsRowOnly() throws {
        let layout = Self.layout(F.landed)
        let cell = TranscriptDrawnCell(frame: CGRect(x: 0, y: 0, width: 760, height: layout.height))
        cell.openLanding = { _ in }
        cell.show(layout, expansion: [:])
        var archived = 0
        cell.archiveLanding = LandingArchive(row: "other") { archived += 1 }
        #expect(cell.archiveButton?.isHidden ?? true)
        cell.archiveLanding = LandingArchive(row: "n") { archived += 1 }
        let button = try #require(cell.archiveButton), details = try #require(cell.landingButton)
        #expect(!button.isHidden && button.keyEquivalent.isEmpty && button.frame.minX > details.frame.maxX)
        let centre = CGPoint(x: button.frame.midX, y: button.frame.midY)
        #expect(cell.press(at: centre) == .archiveLanding && cell.click(at: centre) && archived == 1)
        cell.archiveLanding = nil
        #expect(button.isHidden && !cell.click(at: centre))
    }
    #endif
}
