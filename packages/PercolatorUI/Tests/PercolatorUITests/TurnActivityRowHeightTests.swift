#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The live activity row (#579) renders at exactly its estimate whatever it says, so the row's words and its ticking
/// elapsed time never change the transcript's height while a turn runs.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TurnActivityRowHeightTests {
    private func cellHeight(_ activity: TurnActivity, width: Double) throws -> Double {
        let content = TranscriptCellContent(
            item: .row(.activity(activity)), version: 0, isLoadingOlder: false, rowState: nil, retry: nil, loadEarlier: {},
            openTask: nil, taskKeys: [:], messageActionContext: MessageActionContext(), report: nil
        )
        return try #require(TranscriptCell(rootView: content).fittingHeight(width: width))
    }

    @Test func everyFormOfTheRowRendersAtTheEstimatedHeight() throws {
        // Long ago: the elapsed text shows. Just now: it doesn't yet. nil: no timeline at all.
        let starts: [Date?] = [nil, .now, Date(timeIntervalSinceNow: -4000)]
        let statuses: [TurnActivity.Status] = [
            .working, .thinking, .tool("Bash"), .tools(12), .subagents(2), .checkingPermission,
            .tool(String(repeating: "a_very_long_tool_name_", count: 40)),
        ]
        for width in [200.0, 700.0, 1600.0] {
            for start in starts {
                for status in statuses {
                    let activity = TurnActivity(status: status, startedAt: start)
                    let estimate = RowHeightEstimator.height(for: .row(.activity(activity)), width: width)
                    let rendered = try cellHeight(activity, width: width)
                    #expect(rendered == estimate, "\(status) at \(width), start \(String(describing: start)): rendered \(rendered), estimate \(estimate)")
                }
            }
        }
    }
}
#endif
