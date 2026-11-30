import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1100: the job line under a running call (drawn rows): laid out under the header, wrapping, tinted while waiting, the
/// call's status tinted in its place; the row's height moves only when the line comes or goes.
@Suite(.timeLimit(.minutes(1))) struct ToolJobLayoutTests {
    typealias S = StatusRowLayoutTests

    static let running = ToolJob(line: "swift test PercolatorUI \u{B7} 4m", status: nil, isWaiting: false)
    static let waiting = ToolJob(
        line: "xcodebuild build PercolatorUI iphoneos, behind percolator/wt-01 (test --ui, running 2m) in integrate \u{B7} 1m",
        status: "Queued \u{B7} 1st", isWaiting: true)

    static func bash(_ id: String = "b", job: ToolJob? = nil, seconds: Int? = 360) -> ToolRow {
        ToolRow(id: id, name: "Bash", input: .object(["command": .string("scripts/test.sh PercolatorUI")]), result: nil,
                children: [], activity: seconds.map { ToolActivity(toolUseID: id, elapsedSeconds: $0) }, job: job)
    }

    static func context(width: Double) -> TranscriptLayoutContext {
        var context = S.context
        context.width = width
        return context
    }

    static func region(_ row: RowLayout, _ id: String) -> AccessibleRegion? { row.regions.first { $0.id == id } }

    static func jobText(_ row: RowLayout) -> PieceLayout.PlacedText? {
        row.pieces.flatMap(\.layout.texts).first { $0.layout.string.string.hasPrefix(ToolJobMetrics.arrow) }
    }

    @Test func aRunningJobAddsANeutralLineUnderTheCallWhichKeepsItsOwnStatus() throws {
        let plain = try S.layout(.tool(Self.bash()))
        let row = try S.layout(.tool(Self.bash(job: Self.running)))
        #expect(row.height > plain.height)
        let line = try #require(Self.jobText(row))
        #expect(line.layout.string.string == "\u{21B3} swift test PercolatorUI \u{B7} 4m")
        #expect(Set(line.layout.lines.flatMap(\.runs).map(\.role)) == [.secondary])
        let job = try #require(Self.region(row, "tool-job-b"))
        #expect(job.text == ToolJobRules.text(Self.running))
        // Under the header, which still reads the call's own time.
        let header = try #require(Self.region(row, "tool-line-b"))
        #expect(job.rect.minY >= header.rect.maxY)
        #expect(header.text.hasSuffix(", Running\u{2026} 6m"))
        #expect(S.texts(row).contains("Running\u{2026} 6m"))
    }

    @Test func anEndedCallTheDaemonMatchedStillShowsItsLine() throws {
        // #1101: a backgrounded call returned while its job runs: the line stays, its status is the result's.
        let ended = ToolRow(id: "b", name: "Bash", input: .object(["command": .string("scripts/test.sh PercolatorUI")]),
                            result: ToolResult(toolUseID: "b", content: "started", isError: false, truncated: false), children: [],
                            job: Self.waiting)
        let row = try S.layout(.tool(ended))
        let line = try #require(Self.jobText(row))
        #expect(line.layout.string.string == ToolJobRules.text(Self.waiting))
        #expect(!S.texts(row).contains("Queued \u{B7} 1st"), "the waiting status takes only a running call's place")
    }

    @Test func aWaitingJobTintsTheCallsStatusAndTheWholeReasonWraps() throws {
        let row = try S.layout(.tool(Self.bash(job: Self.waiting)), context: Self.context(width: 320))
        #expect(S.texts(row).contains("Queued \u{B7} 1st"))
        #expect(!S.texts(row).contains("Running\u{2026} 6m"))
        let header = try #require(Self.region(row, "tool-line-b"))
        #expect(header.text.hasSuffix(", Queued \u{B7} 1st"))
        let status = try #require(row.pieces.flatMap(\.layout.texts).first { $0.layout.string.string == "Queued \u{B7} 1st" })
        #expect(Set(status.layout.lines.flatMap(\.runs).map(\.role)) == [.waiting])
        let line = try #require(Self.jobText(row))
        #expect(Set(line.layout.lines.flatMap(\.runs).map(\.role)) == [.waiting])
        // Never truncated: every word is there, on several lines inside the row.
        #expect(line.layout.string.string == ToolJobRules.text(Self.waiting))
        #expect(line.layout.lines.count > 1)
        #expect(line.layout.lines.allSatisfy { Double(line.origin.x) + $0.width <= 320 + 0.5 })
        let wide = try S.layout(.tool(Self.bash(job: Self.waiting)), context: Self.context(width: 1400))
        #expect(row.height > wide.height)
    }

    @Test func theHeightChangesOnlyWhenTheLineComesOrGoes() throws {
        func height(_ job: ToolJob?) throws -> Double { try S.layout(.tool(Self.bash(job: job))).height }
        let later = ToolJob(line: "swift test PercolatorUI \u{B7} 5m", status: nil, isWaiting: false)
        #expect(try height(Self.running) == height(later))
        #expect(try height(Self.running) != height(nil))
    }

    @Test func theRowsVersionFollowsTheJob() {
        func version(_ job: ToolJob?) -> Int { TranscriptItem.row(.tool(Self.bash(job: job))).contentVersion }
        #expect(version(nil) != version(Self.running))
        #expect(version(Self.running) != version(Self.waiting))
    }

    /// A collapsed group's live band shows the member's line too; opened, the member's entry carries it.
    @Test func aGroupMemberCarriesTheLineCollapsedAndExpanded() throws {
        let read = ToolRow(id: "r", name: "Read", input: .object(["file_path": .string("/a")]),
                           result: ToolResult(toolUseID: "r", content: "x", isError: false, truncated: false), children: [])
        let group = TranscriptRow.toolGroup(ToolGroup(tools: [read, Self.bash(job: Self.waiting)]))
        let row = try S.layout(group)
        let live = try #require(Self.region(row, "tool-group-live-b"))
        let band = try #require(Self.region(row, "tool-group-live-job-b"))
        #expect(band.text == ToolJobRules.text(Self.waiting))
        #expect(band.rect.minY >= live.rect.maxY)
        #expect(live.text.hasSuffix(", Queued \u{B7} 1st"))
        #expect(Self.region(row, "tool-job-b") != nil)
        let plain = try S.layout(.toolGroup(ToolGroup(tools: [read, Self.bash()])))
        // The band (closed group) and the entry (open group) both grew.
        let closedFold = try #require(row.folds.first { $0.inverted })
        let plainClosedFold = try #require(plain.folds.first { $0.inverted })
        #expect(closedFold.end - closedFold.start > plainClosedFold.end - plainClosedFold.start)
        #expect(row.height > plain.height)
    }

    /// A closed group's live band shows the member carrying the job even when a newer member runs too.
    @Test func theLiveBandShowsTheMemberWithTheJob() throws {
        let read = ToolRow(id: "r", name: "Read", input: .object(["file_path": .string("/a")]), result: nil, children: [])
        let row = try S.layout(.toolGroup(ToolGroup(tools: [Self.bash(job: Self.waiting), read])))
        #expect(Self.region(row, "tool-group-live-b") != nil)
        #expect(Self.region(row, "tool-group-live-job-b") != nil)
        #expect(Self.region(row, "tool-group-live-r") == nil)
        // Without a job, the newest running member.
        let plain = try S.layout(.toolGroup(ToolGroup(tools: [Self.bash(), read])))
        #expect(Self.region(plain, "tool-group-live-r") != nil)
    }

    /// The call's own permission check outranks the job's waiting status.
    @Test func checkingPermissionWinsOverTheJobsStatus() throws {
        let tool = ToolRow(id: "b", name: "Bash", input: .object(["command": .string("scripts/test.sh")]), result: nil,
                           children: [], activity: ToolActivity(toolUseID: "b", checkingPermission: true), job: Self.waiting)
        let row = try S.layout(.tool(tool))
        #expect(S.texts(row).contains("Checking permission\u{2026}"))
        #expect(!S.texts(row).contains("Queued \u{B7} 1st"))
    }
}
