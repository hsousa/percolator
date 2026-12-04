#if os(macOS)
import AppKit
#endif
import CoreGraphics
import PercolatorClient
import QuartzCore
import SwiftUI
import Testing
@testable import PercolatorUI

/// The spinner turns on the render server (#641): one repeating Core Animation rotation, none under Reduce Motion,
/// never restarted by an update that leaves it spinning.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct GlyphSpinnerArcTests {
    private let green = CGColor(red: 0, green: 1, blue: 0, alpha: 1)
    private let gray = CGColor(gray: 0.5, alpha: 0.5)

    private func rotation(_ arc: GlyphSpinnerArc) -> CABasicAnimation? {
        arc.layer.animation(forKey: GlyphSpinnerArc.animationKey) as? CABasicAnimation
    }

    @Test func itTurnsOnceASecondForeverOnTheRenderServer() throws {
        let arc = GlyphSpinnerArc(lineWidth: 2)
        arc.update(color: green, reduceMotion: false)
        let spin = try #require(rotation(arc))
        #expect(spin.keyPath == "transform.rotation.z")
        #expect(spin.duration == 1)
        #expect(spin.repeatCount == .infinity)
        #expect(spin.byValue as? CGFloat == GlyphSpinnerArc.turn)
        #expect(spin.timingFunction == CAMediaTimingFunction(name: .linear))
        // Kept while the app is in the background or the view leaves its window (cell reuse).
        #expect(!spin.isRemovedOnCompletion)
    }

    @Test func itTurnsClockwiseOnScreen() {
        #if os(macOS)
        #expect(GlyphSpinnerArc.turn == -2 * .pi)
        #else
        #expect(GlyphSpinnerArc.turn == 2 * .pi)
        #endif
    }

    @Test func itStandsStillUnderReduceMotion() {
        let arc = GlyphSpinnerArc(lineWidth: 2)
        arc.update(color: green, reduceMotion: true)
        #expect(rotation(arc) == nil)
        // Still an arc, never a dot or nothing.
        #expect(arc.layer.strokeEnd == GlyphSpinnerArc.strokeEnd)
    }

    @Test func togglingReduceMotionStopsAndRestartsTheTurn() {
        let arc = GlyphSpinnerArc(lineWidth: 2)
        arc.update(color: green, reduceMotion: false)
        #expect(rotation(arc) != nil)
        arc.update(color: green, reduceMotion: true)
        #expect(rotation(arc) == nil)
        arc.update(color: green, reduceMotion: false)
        #expect(rotation(arc) != nil)
    }

    @Test func anUpdateThatKeepsSpinningNeverRestartsTheTurn() throws {
        let arc = GlyphSpinnerArc(lineWidth: 2)
        arc.update(color: green, reduceMotion: false)
        let first = try #require(rotation(arc))
        arc.update(color: green, reduceMotion: false)
        arc.update(color: gray, reduceMotion: false)
        #expect(rotation(arc) === first)
        #expect(arc.layer.strokeColor == gray)
    }

    @Test func theArcIsARoundCappedOpenStrokeFittedToTheBounds() throws {
        let arc = GlyphSpinnerArc(lineWidth: 2)
        arc.update(color: green, reduceMotion: false)
        arc.layout(in: CGRect(x: 0, y: 0, width: 12, height: 12), scale: 2)
        #expect(arc.layer.lineWidth == 2)
        #expect(arc.layer.lineCap == .round)
        #expect(arc.layer.fillColor == nil)
        #expect(arc.layer.strokeColor == green)
        #expect(arc.layer.strokeStart == 0)
        #expect(arc.layer.strokeEnd == 0.7)
        #expect(arc.layer.frame == CGRect(x: 0, y: 0, width: 12, height: 12))
        #expect(arc.layer.contentsScale == 2)
        // Inset by half the line so the stroke stays inside the square (as the SwiftUI arc's padding did).
        let path = try #require(arc.layer.path)
        #expect(path.boundingBoxOfPath == CGRect(x: 1, y: 1, width: 10, height: 10))
        // Turns about its centre.
        #expect(arc.layer.anchorPoint == CGPoint(x: 0.5, y: 0.5))
    }

    /// The system may strip a layer's animations (window moves, app life cycle): re-entering a window resumes the turn
    /// unless Reduce Motion holds it still.
    @Test func resumingRestoresAStrippedTurnButNeverUnderReduceMotion() {
        let arc = GlyphSpinnerArc(lineWidth: 2)
        arc.resume()
        #expect(rotation(arc) == nil, "never spins before its first update")
        arc.update(color: green, reduceMotion: false)
        arc.layer.removeAllAnimations()
        arc.resume()
        #expect(rotation(arc) != nil)
        arc.update(color: green, reduceMotion: true)
        arc.resume()
        #expect(rotation(arc) == nil)
    }

    /// Every spinner shows the same angle (as the old wall-clock rotation did): turns start on a whole second of media
    /// time, whenever the spinner appeared.
    @Test func everySpinnerTurnsInPhase() throws {
        let arcs = (0..<2).map { _ in GlyphSpinnerArc(lineWidth: 2) }
        for arc in arcs { arc.update(color: green, reduceMotion: false) }
        let starts = try arcs.map { try #require(rotation($0)).beginTime }
        for start in starts {
            #expect(start == start.rounded(.down))
            #expect(start <= CACurrentMediaTime())
            #expect(start > CACurrentMediaTime() - 2)
        }
    }

    /// The stroke runs clockwise on screen from 3 o'clock, like the turn, so the still arc (Reduce Motion) has its gap
    /// at the top right on both platforms: from the start the path heads towards 6 o'clock (screen down).
    @Test func theArcIsDrawnClockwiseOnScreen() throws {
        let arc = GlyphSpinnerArc(lineWidth: 2)
        arc.layout(in: CGRect(x: 0, y: 0, width: 12, height: 12), scale: 2)
        let path = try #require(arc.layer.path)
        var points: [CGPoint] = []
        path.applyWithBlock { element in
            let count: Int
            switch element.pointee.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            default: count = 0
            }
            for index in 0..<count { points.append(element.pointee.points[index]) }
        }
        let start = try #require(points.first)
        #expect(abs(start.x - 11) < 0.001 && abs(start.y - 6) < 0.001, "starts at 3 o'clock")
        let next = try #require(points.dropFirst().first)
        #if os(macOS)
        #expect(next.y < start.y, "y up: screen down is -y")
        #else
        #expect(next.y > start.y, "y down: screen down is +y")
        #endif
    }

    /// A host laid out before it has a screen reports scale 0: keep the last real scale rather than draw nothing.
    @Test func aScaleOfZeroKeepsTheLastScale() {
        let arc = GlyphSpinnerArc(lineWidth: 2)
        arc.layout(in: CGRect(x: 0, y: 0, width: 12, height: 12), scale: 3)
        arc.layout(in: CGRect(x: 0, y: 0, width: 12, height: 12), scale: 0)
        #expect(arc.layer.contentsScale == 3)
    }

    @Test func aLayoutChangeKeepsTheTurn() throws {
        let arc = GlyphSpinnerArc(lineWidth: 2)
        arc.update(color: green, reduceMotion: false)
        let first = try #require(rotation(arc))
        arc.layout(in: CGRect(x: 0, y: 0, width: 20, height: 20), scale: 1)
        #expect(rotation(arc) === first)
    }
}

#if os(macOS)
/// The AppKit host: a working glyph draws the turning arc at the glyph's square, decorative to clicks.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct GlyphSpinnerHostTests {
    private func spinners(in view: NSView) -> [GlyphSpinnerNSView] {
        ((view as? GlyphSpinnerNSView).map { [$0] } ?? []) + view.subviews.flatMap { spinners(in: $0) }
    }

    private func host(_ glyph: StatusGlyph) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: glyph.environment(\._accessibilityReduceMotion, false))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    @Test func aWorkingGlyphTurnsOnTheRenderServer() throws {
        let window = host(StatusGlyph(.working))
        defer { window.close() }
        let content = try #require(window.contentView)
        let spinner = try #require(spinners(in: content).first)
        spinner.layoutSubtreeIfNeeded()
        let arc = spinner.arc.layer
        #expect(arc.animation(forKey: GlyphSpinnerArc.animationKey) != nil)
        #expect(arc.superlayer === spinner.layer)
        #expect(spinner.bounds.size == CGSize(width: SidebarMetrics.glyph, height: SidebarMetrics.glyph))
        #expect(arc.frame == spinner.bounds)
        #expect(arc.contentsScale == window.backingScaleFactor)
        #expect(arc.strokeColor != nil)
        #expect(spinner.hitTest(NSPoint(x: 1, y: 1)) == nil)
        // Re-entering a window resumes a turn the system stripped.
        let parent = try #require(spinner.superview)
        arc.removeAllAnimations()
        spinner.removeFromSuperview()
        parent.addSubview(spinner)
        #expect(arc.animation(forKey: GlyphSpinnerArc.animationKey) != nil)
    }

    /// `.secondary` (creating, the transcript's activity line) is a hierarchical style: it must resolve to a visible
    /// colour, not clear.
    @Test func theSecondaryToneResolvesVisible() throws {
        let window = host(StatusGlyph(.creating))
        defer { window.close() }
        let content = try #require(window.contentView)
        let spinner = try #require(spinners(in: content).first)
        let stroke = try #require(spinner.arc.layer.strokeColor)
        #expect(stroke.alpha > 0.2)
    }

    /// SwiftUI may size the view without a layout pass: the arc follows the frame itself.
    @Test func aFrameChangeRefitsTheArcWithoutALayoutPass() {
        let spinner = GlyphSpinnerNSView(frame: .zero)
        spinner.setFrameSize(NSSize(width: 20, height: 20))
        #expect(spinner.arc.layer.frame == CGRect(x: 0, y: 0, width: 20, height: 20))
        #expect(spinner.arc.layer.path?.boundingBoxOfPath == CGRect(x: 1, y: 1, width: 18, height: 18))
    }

    /// A transcript cell refreshes only when its input changes: an appearance switch must still re-tone the arc.
    @Test func anAppearanceSwitchRetonesTheArc() async throws {
        let window = host(StatusGlyph(.creating))
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        let content = try #require(window.contentView)
        let spinner = try #require(spinners(in: content).first)
        // The re-tone lands on a later SwiftUI update: wait for it, never a fixed interval (#1139). `.secondary` is dark
        // on light and light on dark.
        #expect(await waitUntil { (0..<0.5).contains(Self.luma(spinner.arc.layer.strokeColor)) })
        window.appearance = NSAppearance(named: .darkAqua)
        #expect(await waitUntil { Self.luma(spinner.arc.layer.strokeColor) > 0.5 })
    }

    /// The colour's mean sRGB component; -1 for none.
    private static func luma(_ color: CGColor?) -> CGFloat {
        guard let color, let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let components = color.converted(to: srgb, intent: .defaultIntent, options: nil)?.components,
              components.count >= 3 else { return -1 }
        return (components[0] + components[1] + components[2]) / 3
    }

    @Test func onlyTheSpinnerStatesHostOne() throws {
        for (state, spins) in [(SidebarModel.GlyphState.working, true), (.creating, true), (.idle, false), (.unread, false)] {
            let window = host(StatusGlyph(state, kind: .root))
            defer { window.close() }
            let content = try #require(window.contentView)
            #expect(spinners(in: content).isEmpty != spins, "\(state)")
        }
    }
}
#endif
