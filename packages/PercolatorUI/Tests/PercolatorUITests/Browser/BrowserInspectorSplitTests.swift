import CoreGraphics
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The docked Web Inspector's split (#417): geometry, clamping and per-tab memory.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserInspectorSplitTests {
    static let tabID = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    @Test func theInspectorTakesItsShareOfThePaneBelowTheDivider() {
        let total = 600 + BrowserInspectorSplit.dividerThickness
        #expect(BrowserInspectorSplit.inspectorHeight(fraction: 0.4, total: total) == 240)
        #expect(BrowserInspectorSplit.inspectorHeight(fraction: BrowserInspectorSplit.defaultFraction, total: total) == 240)
    }

    @Test func bothSidesKeepTheirMinimumWhenThereIsRoom() {
        let total = 300 + BrowserInspectorSplit.dividerThickness
        #expect(BrowserInspectorSplit.inspectorHeight(fraction: 0.1, total: total) == BrowserInspectorSplit.minPane)
        #expect(BrowserInspectorSplit.inspectorHeight(fraction: 0.9, total: total) == 300 - BrowserInspectorSplit.minPane)
    }

    @Test func aTinyPaneSplitsProportionallyAndNeverGoesNegative() {
        let total = 100 + BrowserInspectorSplit.dividerThickness
        #expect(BrowserInspectorSplit.inspectorHeight(fraction: 0.5, total: total) == 50)
        #expect(BrowserInspectorSplit.inspectorHeight(fraction: 0.5, total: 2) == 0)
        #expect(BrowserInspectorSplit.inspectorHeight(fraction: 0.5, total: 0) == 0)
    }

    @Test func aDragGivesTheClampedFractionOfTheInspectorsNewHeight() {
        let total = 600 + BrowserInspectorSplit.dividerThickness
        #expect(BrowserInspectorSplit.fraction(inspectorHeight: 300, total: total) == 0.5)
        #expect(BrowserInspectorSplit.fraction(inspectorHeight: -50, total: total) == BrowserInspectorSplit.fractionRange.lowerBound)
        #expect(BrowserInspectorSplit.fraction(inspectorHeight: 900, total: total) == BrowserInspectorSplit.fractionRange.upperBound)
        #expect(BrowserInspectorSplit.fraction(inspectorHeight: 100, total: 0) == BrowserInspectorSplit.defaultFraction)
        #expect(BrowserInspectorSplit.clamp(.nan) == BrowserInspectorSplit.defaultFraction)
    }

    @Test func eachTabRemembersItsOwnSplit() {
        let splits = BrowserInspectorSplits()
        let other = BrowserTabID(host: Self.tabID.host, local: "other")
        #expect(splits.fraction(for: Self.tabID) == BrowserInspectorSplit.defaultFraction)
        splits.set(0.7, for: Self.tabID)
        splits.set(2, for: other)
        #expect(splits.fraction(for: Self.tabID) == 0.7)
        #expect(splits.fraction(for: other) == BrowserInspectorSplit.fractionRange.upperBound)
    }
}
