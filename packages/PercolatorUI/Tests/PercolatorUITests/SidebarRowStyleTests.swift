import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The sidebar row's pure style and timing seams: colours, weight, dimming, `+` visibility, the spinner's pause and the
/// elapsed-time schedule.
struct SidebarRowStyleTests {
    // MARK: Diff colours

    @Test func aSelectedRowDrawsItsDiffStatWhite() {
        #expect(SidebarRowText.diffTone(selected: true) == .init(added: .white, removed: .white))
        #expect(SidebarRowText.diffTone(selected: false) == .init(added: .diffAdded, removed: .diffRemoved))
    }

    // MARK: Row style

    @Test func anUnreadRowsTitleIsBold() {
        #expect(SidebarRowStyle(content: SidebarRowContent(name: "a", glyph: .unread)).titleWeight == .bold)
        for glyph in [SidebarModel.GlyphState.idle, .working, .waitingApproval, .stopped] {
            #expect(SidebarRowStyle(content: SidebarRowContent(name: "a", glyph: glyph)).titleWeight == .regular, "\(glyph)")
        }
    }

    @Test func newSessionShowsOnlyWhileHoveredOrSelected() {
        #expect(!SidebarRowStyle.showsNewSession(hovering: false, selected: false))
        #expect(SidebarRowStyle.showsNewSession(hovering: true, selected: false))
        #expect(SidebarRowStyle.showsNewSession(hovering: false, selected: true))
        #expect(SidebarRowStyle.showsNewSession(hovering: true, selected: true))
    }

    // MARK: Spinner

    @Test func theSpinnerStandsStillUnderReduceMotion() {
        #expect(GlyphSpinner.isPaused(reduceMotion: true))
        #expect(!GlyphSpinner.isPaused(reduceMotion: false))
        let dates = [0.0, 0.25, 0.5, 0.75].map { Date(timeIntervalSinceReferenceDate: 1000 + $0) }
        #expect(dates.map { GlyphSpinner.rotation(at: $0, reduceMotion: true) } == [0, 0, 0, 0])
        #expect(dates.map { GlyphSpinner.rotation(at: $0, reduceMotion: false) } == [0, 90, 180, 270])
    }

    // MARK: Elapsed schedule

    private let start = Date(timeIntervalSinceReferenceDate: 5000)

    private func entries(_ schedule: ElapsedSchedule, mode: TimelineScheduleMode, limit: Int = 5) -> [Date] {
        Array(schedule.entries(from: start, mode: mode).prefix(limit))
    }

    @Test func aNonTickingScheduleHasExactlyOneEntry() {
        #expect(entries(ElapsedSchedule(ticking: false), mode: .normal) == [start])
        #expect(entries(ElapsedSchedule(ticking: false), mode: .lowFrequency) == [start])
    }

    @Test func aTickingScheduleTicksEverySecondOrEveryMinuteInLowFrequency() {
        #expect(entries(ElapsedSchedule(ticking: true), mode: .normal) == (0..<5).map { start.addingTimeInterval(Double($0)) })
        #expect(
            entries(ElapsedSchedule(ticking: true), mode: .lowFrequency) == (0..<5).map { start.addingTimeInterval(Double($0) * 60) }
        )
    }

    @Test func onlyAWorkingTurnTicks() {
        let started = Date(timeIntervalSinceReferenceDate: 1)
        #expect(ElapsedSchedule.ticks(SidebarRowContent(name: "a", glyph: .working, turnStartedAt: started)))
        #expect(!ElapsedSchedule.ticks(SidebarRowContent(name: "a", glyph: .working)))
        for glyph in [SidebarModel.GlyphState.waitingApproval, .waitingQuestion, .creating, .idle, .unread] {
            #expect(!ElapsedSchedule.ticks(SidebarRowContent(name: "a", glyph: glyph, turnStartedAt: started)), "\(glyph)")
        }
    }

    /// Elapsed time shows only where it ticks: a waiting row keeps its turn start but would freeze "28s".
    @Test func onlyAWorkingTurnShowsElapsedTime() {
        let started = Date(timeIntervalSinceReferenceDate: 1)
        let now = started.addingTimeInterval(28)
        let working = SidebarRowContent(name: "a", glyph: .working, turnStartedAt: started)
        #expect(SidebarRowText.help(working, now: now) == "Working 28s")
        #expect(SidebarRowText.accessibilityLabel(working, provider: nil, now: now).contains("28s"))
        #expect(SidebarRowText.help(working, now: now.addingTimeInterval(1)) == "Working 29s", "it ticks")
        for glyph in [SidebarModel.GlyphState.waitingApproval, .waitingQuestion, .creating, .stopped] {
            let waiting = SidebarRowContent(name: "a", glyph: glyph, turnStartedAt: started)
            let help = SidebarRowText.help(waiting, now: now)
            #expect(help?.contains("28s") == false, "\(glyph): \(String(describing: help))")
            #expect(!SidebarRowText.accessibilityLabel(waiting, provider: nil, now: now).contains("28s"), "\(glyph)")
        }
    }

    // MARK: Huge diffs

    @Test(arguments: [(999, "+999", "−999"), (1_000, "+999+", "−999+"), (100_000, "+999+", "−999+")])
    func hugeDiffsAreCappedAt999(count: Int, added: String, removed: String) {
        let git = SidebarRowText.git(GitSummary(branch: "b", additions: count, deletions: count), fallbackBranch: nil)
        #expect(git?.added == added)
        #expect(git?.removed == removed)
    }

    // MARK: Approval layout

    @Test func theApprovalPartWrapsBelowItsInlineWidth() {
        let layout = ApprovalPartLayout(inlineWidth: 220, spacing: 4)
        #expect(!layout.isInline(width: 219))
        #expect(layout.isInline(width: 220))
        #expect(layout.isInline(width: 221))
        #expect(layout.isInline(width: nil), "an unconstrained proposal is inline")
    }

    // MARK: Git fallback

    @Test func dirtyFilesWithoutALineStatStillShow() {
        let one = SidebarRowText.git(GitSummary(branch: "b", dirtyFiles: 1), fallbackBranch: nil)
        #expect(one?.files == "1 file" && one?.added == nil && one?.isClean == false)
        let many = SidebarRowText.git(GitSummary(branch: "b", dirtyFiles: 3), fallbackBranch: nil)
        #expect(many?.files == "3 files")
        #expect(SidebarRowText.git(GitSummary(branch: "b", additions: 2, dirtyFiles: 3), fallbackBranch: nil)?.files == nil,
                "a line stat wins")
        #expect(SidebarRowText.git(GitSummary(branch: "b"), fallbackBranch: nil)?.files == nil)
        let label = SidebarRowText.accessibilityLabel(
            SidebarRowContent(name: "a", glyph: .idle, git: GitSummary(branch: "b", dirtyFiles: 3)), provider: nil, now: start
        )
        #expect(label.contains("3 files changed"), "\(label)")
        #expect(!label.contains("No changes"), "\(label)")
    }
}
