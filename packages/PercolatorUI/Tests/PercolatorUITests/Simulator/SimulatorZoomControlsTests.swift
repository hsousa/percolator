#if os(macOS)
import AppKit
#endif
import CoreGraphics
import Foundation
import Testing

@testable import PercolatorUI

@Suite("SimulatorZoomControls", .timeLimit(.minutes(1)))
struct SimulatorZoomControlsTests {
    private static let area = CGSize(width: 400, height: 600)
    private static let content = CGRect(x: 100, y: 50, width: 200, height: 500)

    @Test func atFitOnlyZoomInAndActualSizeAreOn() {
        let state = SimulatorZoomButtons.make(zoom: .fit, enabled: true)
        #expect(state == SimulatorZoomButtons(zoomIn: true, zoomOut: false, fit: false, actualSize: true, isFit: true))
    }

    @Test func zoomedEverythingIsOnUntilTheTop() {
        let zoomed = SimulatorZoom.fit.zoomed(to: 2, anchor: CGPoint(x: 200, y: 300), content: Self.content, area: Self.area)
        #expect(SimulatorZoomButtons.make(zoom: zoomed, enabled: true)
            == SimulatorZoomButtons(zoomIn: true, zoomOut: true, fit: true, actualSize: true, isFit: false))
        let top = zoomed.zoomed(to: SimulatorZoom.maxScale, anchor: CGPoint(x: 200, y: 300), content: Self.content, area: Self.area)
        #expect(!SimulatorZoomButtons.make(zoom: top, enabled: true).zoomIn)
    }

    /// Below fit (Actual Size on a large pane) Zoom Out has nowhere to go; Fit and Zoom In bring it back.
    @Test func belowFitZoomOutIsOff() {
        let small = SimulatorZoom.fit.zoomed(to: 0.5, anchor: .zero, content: Self.content, area: Self.area)
        #expect(SimulatorZoomButtons.make(zoom: small, enabled: true)
            == SimulatorZoomButtons(zoomIn: true, zoomOut: false, fit: true, actualSize: true, isFit: false))
    }

    @Test func noPictureNothingIsOn() {
        let state = SimulatorZoomButtons.make(zoom: .fit, enabled: false)
        #expect(state == SimulatorZoomButtons(zoomIn: false, zoomOut: false, fit: false, actualSize: false, isFit: true))
    }

    @Test func theZoomButtonsSitInlineOnlyWhenTheBarIsWideEnough() {
        #expect(!SimulatorToolbarLayout.showsInlineZoom(width: SimulatorToolbarLayout.inlineZoomMinWidth - 1))
        #expect(SimulatorToolbarLayout.showsZoom(width: 0, besideSound: false) && !SimulatorToolbarLayout.showsZoom(width: .nan, besideSound: true))
        #expect(SimulatorToolbarLayout.showsInlineZoom(width: SimulatorToolbarLayout.inlineZoomMinWidth))
        #expect(!SimulatorToolbarLayout.showsInlineZoom(width: .nan))
        #expect(SimulatorToolbarLayout.inlineZoomMinWidth > SimulatorToolbarLayout.wideMinWidth)
    }

    #if os(macOS)
    /// ⌘= / ⌘+ zoom in, ⌘- out, ⌘0 fit; anything else (other modifiers, plain keys) is not a zoom key.
    @Test func zoomKeys() {
        #expect(SimulatorZoomKey(characters: "=", modifiers: .command) == .zoomIn)
        #expect(SimulatorZoomKey(characters: "+", modifiers: [.command, .shift]) == .zoomIn)
        #expect(SimulatorZoomKey(characters: "-", modifiers: .command) == .zoomOut)
        #expect(SimulatorZoomKey(characters: "0", modifiers: .command) == .fit)
        #expect(SimulatorZoomKey(characters: "0", modifiers: []) == nil)
        #expect(SimulatorZoomKey(characters: "0", modifiers: [.command, .option]) == nil)
        #expect(SimulatorZoomKey(characters: "1", modifiers: .command) == nil, "⌘1 switches sessions")
        #expect(SimulatorZoomKey(characters: nil, modifiers: .command) == nil)
    }
    #endif
}
