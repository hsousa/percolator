import PercolatorProtocol
import Testing
@testable import Percolator_Dev

struct InspectorWidthTests {
    @Test func idealIsTheFractionOfTheWindowWithinTheColumnLimits() {
        #expect(InspectorWidth.ideal(fraction: 0.3, total: 1000) == 300)
        #expect(InspectorWidth.ideal(fraction: 0.3, total: 400) == InspectorWidth.minimum) // 120 -> 220
        #expect(InspectorWidth.ideal(fraction: 0.3, total: 3000) == InspectorWidth.maximum) // 900 -> 520
    }

    @Test func unknownWindowWidthFallsBackToTheDefaultIdeal() {
        #expect(InspectorWidth.ideal(fraction: 0.3, total: 0) == InspectorWidth.fallbackIdeal)
        #expect(InspectorWidth.ideal(fraction: 0.3, total: .nan) == InspectorWidth.fallbackIdeal)
    }

    @Test func fractionIsTheShareOfTheWindowClampedToTheDaemonsRange() {
        #expect(InspectorWidth.fraction(width: 250, total: 1000) == 0.25)
        #expect(InspectorWidth.fraction(width: 10, total: 1000) == SessionLayout.fractionRange.lowerBound)
        #expect(InspectorWidth.fraction(width: 900, total: 1000) == SessionLayout.fractionRange.upperBound)
    }

    @Test func aWidthThePanelWasGivenIsNotAResize() {
        // Applying the persisted fraction (or its clamp) must never write back.
        #expect(InspectorWidth.resizedFraction(measured: 300, daemonFraction: 0.3, total: 1000) == nil)
        #expect(InspectorWidth.resizedFraction(measured: 520, daemonFraction: 0.3, total: 3000) == nil) // clamped by max
        #expect(InspectorWidth.resizedFraction(measured: 301.5, daemonFraction: 0.3, total: 1000) == nil) // rounding noise
    }

    @Test func aDifferentWidthIsAResizeAsAFraction() {
        #expect(InspectorWidth.resizedFraction(measured: 400, daemonFraction: 0.3, total: 1000) == 0.4)
    }

    @Test func noResizeIsReportedWithoutAUsableMeasurement() {
        #expect(InspectorWidth.resizedFraction(measured: 0, daemonFraction: 0.3, total: 1000) == nil)
        #expect(InspectorWidth.resizedFraction(measured: 400, daemonFraction: 0.3, total: 0) == nil)
        #expect(InspectorWidth.resizedFraction(measured: .nan, daemonFraction: 0.3, total: 1000) == nil)
    }
}
