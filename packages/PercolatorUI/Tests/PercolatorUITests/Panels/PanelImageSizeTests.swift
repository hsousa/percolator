import CoreGraphics
import Foundation
import Testing
import PercolatorClient
@testable import PercolatorUI

/// A remote image's size and its box's room (#1663).
@Suite(.timeLimit(.minutes(1))) struct PanelImageSizeTests {
    private static let wide = CGSize(width: 1200, height: 600)

    @Test func itIsNeverEnlargedAndKeepsItsProportions() {
        #expect(PanelImageSize.shown(width: nil, height: nil, pixels: Self.wide) == Self.wide)
        #expect(PanelImageSize.shown(width: 600, height: 999, pixels: Self.wide) == CGSize(width: 600, height: 300))
        #expect(PanelImageSize.shown(width: nil, height: 300, pixels: Self.wide) == CGSize(width: 600, height: 300))
        #expect(PanelImageSize.shown(width: 5000, height: nil, pixels: Self.wide) == Self.wide)
    }

    @Test func beforeItArrivesOnlyAWholeSizeSaysTheRoom() {
        #expect(PanelImageSize.shown(width: 640, height: 360, pixels: nil) == CGSize(width: 640, height: 360))
        #expect(PanelImageSize.shown(width: 640, height: nil, pixels: nil) == nil)
        #expect(PanelImageSize.shown(width: 640, height: 360, pixels: .zero) == CGSize(width: 640, height: 360))
    }

    @Test func aBoxTakesTheImagesRoomButNeverLessThanItsWidth() {
        #expect(PanelImageBoxLayout(size: CGSize(width: 800, height: 400)).room(column: 400) == CGSize(width: 400, height: 200))
        #expect(PanelImageBoxLayout(size: CGSize(width: 20, height: 20)).room(column: 900) == CGSize(width: PanelImageBoxLayout.width, height: 20))
        #expect(PanelImageBoxLayout(size: nil).room(column: 300) == CGSize(width: 300, height: 0))
    }

    @Test func theBoxSaysWhy() {
        #expect(PanelImageText.reason(.refused(nil)) == PanelImageText.refused)
        #expect(PanelImageText.reason(.refused("private")) == "private")
        #expect(PanelImageText.reason(.failed("404")) == "404" && PanelImageText.reason(.failed(nil)) == nil)
        #expect(PanelImageText.reason(.loading) == nil && PanelImageText.reason(.notAllowed(host: "x")) == nil)
    }
}
