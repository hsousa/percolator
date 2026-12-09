#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import PercolatorUI

/// #871: the flash over the row a jump landed on, in a real table.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptHighlightTests {
    typealias Rows = TranscriptDrawnRowsTests

    private func tints(_ table: NSTableView) -> [TranscriptHighlightView] {
        table.subviews.compactMap { $0 as? TranscriptHighlightView }
    }

    private func opened(reduceMotion: Bool) async throws -> (TranscriptRetargetTests.Opened, NSTableView, ManualClock) {
        let opened = try await TranscriptRetargetTests.Opened(Rows.proseRows(30))
        let clock = ManualClock()
        opened.coordinator.core.highlightClock = clock
        opened.coordinator.reduceMotionOverride = reduceMotion
        return (opened, try #require(opened.probe.table), clock)
    }

    @Test func theTintCoversItsRowFadesAndGoes() async throws {
        let (opened, table, clock) = try await opened(reduceMotion: false)
        let coordinator = opened.coordinator
        coordinator.core.highlight(rowID: "row-29")
        let tint = try #require(tints(table).first)
        let tableRow = try #require(coordinator.tableRow(forID: "row-29"))
        // Its content and a work gap around it (#1338).
        let row = TranscriptGap.highlight(of: table.rect(ofRow: tableRow), gap: coordinator.gap(ofTableRow: tableRow))
        #expect(tint.frame.minY == row.minY)
        #expect(tint.frame.height == row.height)
        #expect(tint.hitTest(CGPoint(x: tint.frame.midX, y: tint.frame.midY)) == nil)
        #expect(!tint.isAccessibilityElement())
        tint.display()
        await clock.waitForSleepers(1)
        clock.advance(by: TranscriptHostCore.highlightDuration)
        await clock.waitForSleepers(1)
        #expect(tints(table).count == 1)
        clock.advance(by: .seconds(TranscriptHostCore.highlightFade))
        #expect(await waitUntil { tints(table).isEmpty })
    }

    @Test func underReduceMotionItGoesWithoutFading() async throws {
        let (opened, table, clock) = try await opened(reduceMotion: true)
        opened.coordinator.core.highlight(rowID: "row-29")
        await clock.waitForSleepers(1)
        clock.advance(by: TranscriptHostCore.highlightDuration)
        #expect(await waitUntil { tints(table).isEmpty })
    }

    @Test func aNewHighlightReplacesTheLastAndARetargetClearsIt() async throws {
        let (opened, table, _) = try await opened(reduceMotion: false)
        opened.coordinator.core.highlight(rowID: "row-28")
        opened.coordinator.core.highlight(rowID: "row-29")
        #expect(tints(table).count == 1)
        opened.retarget(to: TranscriptRetargetTests.rowsB(0 ..< 5))
        #expect(await waitUntil { tints(table).isEmpty })
    }
}
#endif
