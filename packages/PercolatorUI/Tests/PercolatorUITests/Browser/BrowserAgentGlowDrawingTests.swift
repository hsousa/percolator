import QuartzCore
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1679, #1681: the glow around a page an agent drives, for AppKit's layers (y up) and UIKit's (y down).
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserAgentGlowDrawingTests {
    private static let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)

    @Test func itPulsesUnlessMotionIsReduced() {
        let glow = BrowserAgentGlowDrawing(yPointsUp: false)
        glow.applyMotion(reduceMotion: true)
        #expect(!glow.isPulsing)
        glow.applyMotion(reduceMotion: false)
        glow.applyMotion(reduceMotion: false)
        #expect(glow.isPulsing)
        #expect(glow.layer.animation(forKey: BrowserAgentGlowDrawing.animationKey)?.isRemovedOnCompletion == false)
        glow.applyMotion(reduceMotion: true)
        #expect(!glow.isPulsing)
    }

    @Test(arguments: [true, false]) func eachFadeRunsInwardsFromItsEdge(yPointsUp: Bool) {
        let glow = BrowserAgentGlowDrawing(yPointsUp: yPointsUp)
        glow.layout(in: Self.bounds, corners: RectangleCornerRadii(), scale: 3)
        #expect(glow.line.contentsScale == 3)
        let depth = BrowserAgentGlowDrawing.depth
        let (low, high) = (CGRect(x: 0, y: 0, width: 200, height: depth), CGRect(x: 0, y: 100 - depth, width: 200, height: depth))
        #expect(glow.fades[0].frame == (yPointsUp ? high : low), "top")
        #expect(glow.fades[1].frame == (yPointsUp ? low : high), "bottom")
        for fade in glow.fades.prefix(2) { #expect(fade.startPoint.y == (fade.frame == low ? 0 : 1)) }
        #expect(glow.fades[2].frame.minX == 0 && glow.fades[2].startPoint.x == 0)
        #expect(glow.fades[3].frame.maxX == 200 && glow.fades[3].startPoint.x == 1)
    }

    /// Only the top leading corner is round: the path leaves out that corner of the screen, wherever y starts.
    @Test(arguments: [true, false]) func theLineFollowsTheCornersAsSeen(yPointsUp: Bool) throws {
        let glow = BrowserAgentGlowDrawing(yPointsUp: yPointsUp)
        glow.layout(in: Self.bounds, corners: RectangleCornerRadii(topLeading: 30))
        let path = try #require(glow.line.path)
        #expect(!path.contains(CGPoint(x: 2, y: yPointsUp ? 98 : 2)))
        for corner in [CGPoint(x: 2, y: yPointsUp ? 2 : 98), CGPoint(x: 198, y: 2), CGPoint(x: 198, y: 98)] {
            #expect(path.contains(corner))
        }
    }

    @Test func aTinyPageKeepsItsFadesInside() {
        let glow = BrowserAgentGlowDrawing(yPointsUp: false)
        glow.layout(in: CGRect(x: 0, y: 0, width: 10, height: 8), corners: RectangleCornerRadii())
        #expect(glow.fades.map { min($0.frame.width, $0.frame.height) } == [4, 4, 4, 4])
    }

    @Test func theFadeEndsClearInTheAccent() throws {
        let glow = BrowserAgentGlowDrawing(yPointsUp: false)
        glow.apply(accent: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        #expect(glow.line.strokeColor?.alpha == 1)
        for fade in glow.fades {
            let colors = try #require(fade.colors as? [CGColor])
            #expect(colors.map(\.alpha) == [0.55, 0])
        }
    }
}
