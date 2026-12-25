import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The sidebar row's pure style and timing seams: colours, weight, dimming, `+` visibility and the
/// elapsed-time schedule.
@Suite(.timeLimit(.minutes(1))) struct SidebarRowStyleTests {
    // MARK: Selection

    @Test(arguments: [
        (SidebarModel.GlyphState.waitingApproval, true), (.waitingQuestion, true), (.unread, true),
        (.idle, false), (.working, false), (.limited, false), (.stopped, false), (.missing, false), (.creating, false),
        (.background, false), (.done, false), (.blocked, true), (.failed, true), (.handoff, true), (.building, false), (.queued, false),
        (.mergeQueued, false), (.merging, false),
    ])
    func onlyWaitingUnreadBlockedFailedAndHandoffNeedAttention(glyph: SidebarModel.GlyphState, expected: Bool) {
        #expect(SidebarRowStyle.needsAttention(glyph) == expected)
    }

    @Test func everyGlyphStateIsClassified() {
        let attention = SidebarModel.GlyphState.allCases.filter { SidebarRowStyle.needsAttention($0) }
        #expect(Set(attention) == [.waitingApproval, .waitingQuestion, .unread, .blocked, .failed, .handoff])
    }

    @Test func theRingNeedsAttentionAndAnActiveWindow() {
        #expect(SidebarRowStyle.showsSelectionRing(needsAttention: true, appearsActive: true))
        #expect(!SidebarRowStyle.showsSelectionRing(needsAttention: true, appearsActive: false))
        #expect(!SidebarRowStyle.showsSelectionRing(needsAttention: false, appearsActive: true))
        #expect(!SidebarRowStyle.showsSelectionRing(needsAttention: false, appearsActive: false))
    }

    @Test func selectionMetricsAreTheDesignValues() {
        #expect(SidebarMetrics.selectionFillOpacity == 0.16)
        #expect(SidebarMetrics.selectionRingOpacity == 0.45)
        #expect(SidebarMetrics.selectionRing == 1)
        #expect(SidebarMetrics.inactiveSelectionOpacity == 0.2)
    }

    // MARK: Row style

    @Test func anUnreadRowsTitleIsBold() {
        #expect(SidebarRowStyle(content: SidebarRowContent(name: "a", glyph: .unread)).titleWeight == .bold)
        for glyph in [SidebarModel.GlyphState.idle, .working, .waitingApproval, .stopped, .background] {
            #expect(SidebarRowStyle(content: SidebarRowContent(name: "a", glyph: glyph)).titleWeight == .regular, "\(glyph)")
        }
    }

    @Test func newSessionShowsOnlyWhileHoveredOrSelected() {
        #expect(!SidebarRowStyle.showsNewSession(hovering: false, selected: false))
        #expect(SidebarRowStyle.showsNewSession(hovering: true, selected: false))
        #expect(SidebarRowStyle.showsNewSession(hovering: false, selected: true))
        #expect(SidebarRowStyle.showsNewSession(hovering: true, selected: true))
    }

    /// Touch has no hover (#1083): the header `+` is always there.
    @Test func newSessionAlwaysShowsWhereTheGeometrySaysSo() {
        #expect(SidebarRowStyle.showsNewSession(hovering: false, selected: false, always: true))
        #expect(!SidebarRowStyle.showsNewSession(hovering: false, selected: false, always: false))
        #expect(SidebarGeometry.touch(scale: 1).alwaysShowsNewSession)
        #expect(!SidebarGeometry.mac.alwaysShowsNewSession)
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

    @Test func aSlotKeepsTheHelpTimelineTickingEvery30Seconds() {
        let slotted = ElapsedSchedule(ticking: false, hasSlot: true)
        let thirty = (0..<5).map { start.addingTimeInterval(Double($0) * 30) }
        #expect(entries(slotted, mode: .normal) == thirty)
        #expect(entries(slotted, mode: .lowFrequency) == thirty)
        #expect(entries(ElapsedSchedule(ticking: false, hasSlot: false), mode: .normal) == [start])
        // A working turn keeps its own 1 s / 60 s rhythm.
        #expect(entries(ElapsedSchedule(ticking: true, hasSlot: true), mode: .normal).dropFirst().first == start.addingTimeInterval(1))
        #expect(
            entries(ElapsedSchedule(ticking: true, hasSlot: true), mode: .lowFrequency).dropFirst().first == start.addingTimeInterval(60)
        )
    }

    @Test func theScheduleForARowFollowsItsTurnAndSlot() throws {
        let started = Date(timeIntervalSinceReferenceDate: 1)
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [
            SlotJob(
                id: "xcode:1", pool: "xcode", weight: 1, state: .running, position: nil, project: "p", worktree: "/w/a",
                sessionID: SlotPresentationTests.mine, label: "build", command: "xcodebuild", enqueuedAt: started, admittedAt: started
            ),
        ])
        let slot = try #require(SlotStatus.of(SlotPresentationTests.mine, in: snapshot))
        #expect(ElapsedSchedule(SidebarRowContent(name: "a", glyph: .idle, slot: slot)) == ElapsedSchedule(ticking: false, hasSlot: true))
        #expect(ElapsedSchedule(SidebarRowContent(name: "a", glyph: .idle)) == ElapsedSchedule(ticking: false, hasSlot: false))
        #expect(
            ElapsedSchedule(SidebarRowContent(name: "a", glyph: .working, turnStartedAt: started, slot: slot))
                == ElapsedSchedule(ticking: true, hasSlot: true)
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

    // MARK: Approval layout

    @Test func theApprovalPartWrapsBelowItsInlineWidth() {
        let layout = ApprovalPartLayout(inlineWidth: 220, spacing: 4)
        #expect(!layout.isInline(width: 219))
        #expect(layout.isInline(width: 220))
        #expect(layout.isInline(width: 221))
        #expect(layout.isInline(width: nil), "an unconstrained proposal is inline")
    }

    // MARK: Trailing items

    static func runningSlot() throws -> SlotStatus {
        let started = Date(timeIntervalSinceReferenceDate: 1)
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [
            SlotJob(
                id: "xcode:1", pool: "xcode", weight: 1, state: .running, position: nil, project: "p", worktree: "/w/a",
                sessionID: SlotPresentationTests.mine, label: "build", command: "xcodebuild", enqueuedAt: started, admittedAt: started
            ),
        ])
        return try #require(SlotStatus.of(SlotPresentationTests.mine, in: snapshot))
    }

    static func queuedSlot() throws -> SlotStatus {
        let holder = SlotPresentationTests.job("xcode:1", state: .running, session: nil, admittedAgo: 60)
        let mine = SlotPresentationTests.job("xcode:2", state: .waiting, position: 2)
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [holder, mine])
        return try #require(SlotStatus.of(SlotPresentationTests.mine, in: snapshot))
    }

    /// #924: a session row's trailing edge holds navigation only (parent marker, children rollup, toggle): build and task
    /// activity is its leading glyph.
    @Test func aSessionRowTrailsWithNavigationOnly() throws {
        let busy = SidebarRowContent(name: "a", glyph: .waitingApproval, runningTasks: 3, slot: try Self.runningSlot())
        #expect(SidebarRowStyle.trailingItems(busy).isEmpty)
        let tasksOnly = SidebarRowContent(name: "a", glyph: .working, runningTasks: 1)
        #expect(SidebarRowStyle.trailingItems(tasksOnly).isEmpty)
        let parent = SidebarRowContent(
            name: "a", glyph: .idle, runningTasks: 1, slot: try Self.runningSlot(),
            childrenRollup: SidebarModel.Rollup(count: 2, needYou: 0, worst: nil), childrenCollapsed: true,
            crossProjectParent: "other"
        )
        #expect(SidebarRowStyle.trailingItems(parent) == [.parentMarker, .childrenRollup, .childrenToggle])
    }

    /// #924: the leading glyph's priority. News (waiting, limit, stop, outcome, unread) and a working turn beat build
    /// activity; building beats queued beats background tasks beats idle.
    @Test func theLeadingGlyphFollowsTheAgreedPriority() throws {
        let running = try Self.runningSlot()
        let queued = try Self.queuedSlot()
        typealias State = SidebarModel.GlyphState
        let held: [State] = [
            .creating, .waitingApproval, .waitingQuestion, .stopped, .missing, .limited, .working, .failed, .blocked, .done,
            .unread,
        ]
        for glyph in held {
            for slot in [running, queued] {
                let content = SidebarRowContent(name: "a", glyph: glyph, runningTasks: 2, slot: slot)
                #expect(content.displayGlyph == glyph, "\(glyph) keeps its glyph over a slot")
            }
        }
        for glyph in [State.idle, .background] {
            let building = SidebarRowContent(name: "a", glyph: glyph, runningTasks: 2, slot: running)
            #expect(building.displayGlyph == .building, "\(glyph)")
            let waiting = SidebarRowContent(name: "a", glyph: glyph, runningTasks: 2, slot: queued)
            #expect(waiting.displayGlyph == .queued, "\(glyph)")
        }
        #expect(SidebarRowContent(name: "a", glyph: .background, runningTasks: 1).displayGlyph == .background)
        #expect(SidebarRowContent(name: "a", glyph: .idle).displayGlyph == .idle)
    }

    @Test func buildingAndQueuedAreQuietGlyphs() {
        for glyph in [SidebarModel.GlyphState.building, .queued] {
            #expect(!SidebarRowStyle.needsAttention(glyph))
            #expect(SidebarRowStyle(content: SidebarRowContent(name: "a", glyph: glyph)).titleWeight == .regular)
        }
        let building = StatusGlyphStyle(state: .building)
        #expect(building.shape == .symbol("hammer") && building.tone == .gray)
        let queued = StatusGlyphStyle(state: .queued)
        #expect(queued.shape == .symbol("hourglass") && queued.tone == .gray)
    }

    /// #924: the tooltip names the state once: the slot line carries it, so no separate "Building" line.
    @Test func aBuildingRowsTooltipAndLabelNameTheBuildOnce() throws {
        let content = SidebarRowContent(name: "a", glyph: .idle, slot: try Self.runningSlot())
        let help = try #require(SidebarRowText.help(content, now: SlotPresentationTests.now))
        #expect(help.components(separatedBy: "\n").filter { $0.contains("build") || $0.contains("Building") }.count == 1, "\(help)")
    }

    /// #894: the collapsed rollup's dot is colour AND words, and an empty project has no rollup.
    @Test func aRollupStyleHasACountADotAndWords() {
        #expect(SidebarRollupStyle(SidebarModel.Rollup(count: 0, needYou: 0, worst: nil)) == nil)
        let quiet = SidebarRollupStyle(SidebarModel.Rollup(count: 4, needYou: 0, worst: nil))
        #expect(quiet?.count == "4" && quiet?.dot == nil && quiet?.wording == "4")
        let tones: [(SidebarModel.Rollup.Worst, SidebarRollupStyle.Tone)] = [
            (.needsApproval, .orange), (.question, .orange), (.failed, .red), (.blocked, .purple), (.handoff, .teal),
        ]
        for (worst, tone) in tones {
            let style = SidebarRollupStyle(SidebarModel.Rollup(count: 7, needYou: 2, worst: worst))
            #expect(style?.dot == tone)
            #expect(style?.wording == "7 · 2 need you")
        }
    }

    /// #894: the tree's elbow reaches from the trunk to the glyph; the last row's trunk stops at the elbow (└), another's
    /// runs through (├).
    @Test func theTreeElbowStopsAtTheLastRowAndRunsThroughOthers() {
        let leading = SidebarMetrics.memberProjectLeading
        let rect = CGRect(x: 0, y: 0, width: 200, height: SidebarMetrics.sessionRowHeight)
        let trunk = SidebarMetrics.trunkX(projectLeading: leading)
        let elbowY = SidebarMetrics.sessionElbowY
        let middle = SidebarTreeElbow(projectLeading: leading, isLast: false, elbowY: elbowY).path(in: rect)
        let last = SidebarTreeElbow(projectLeading: leading, isLast: true, elbowY: elbowY).path(in: rect)
        let below = CGPoint(x: trunk, y: rect.maxY - 1)
        #expect(middle.boundingRect.maxY == rect.maxY && last.boundingRect.maxY <= elbowY + 0.5, "trunk below the elbow only in ├")
        #expect(middle.boundingRect.minY == 0 && last.boundingRect.minY == 0, "both start at the row's top, flush with the row above")
        let reach = leading + SidebarMetrics.sessionGlyphIndent - SidebarMetrics.treeElbowGap
        #expect(abs(middle.boundingRect.maxX - reach) < 0.01 && abs(last.boundingRect.maxX - reach) < 0.01)
        _ = below
    }
}
