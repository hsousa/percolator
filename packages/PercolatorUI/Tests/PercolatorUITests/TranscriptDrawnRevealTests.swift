#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import PercolatorUI

/// #233: a streamed chunk's new text fades in on the drawn cell; the shown text stays opaque, a finished reply ends
/// drawn as laid out, and nothing fades under Reduce Motion, with the reveal off, or for another row or width.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptDrawnRevealTests {
    static let width = 760.0
    static let context = TranscriptLayoutContext(width: 600, bodySize: TranscriptType.designBodySize, linkingFiles: false)
    static let first = "Hello there."
    static let second = "Hello there.\n\nA second paragraph arrives."

    @MainActor final class Fixture {
        let pieces = TranscriptPieceCache()
        let markdown = MarkdownBlockCache(countLimit: 10)
        let clock = ManualClock()
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: TranscriptDrawnRevealTests.width, height: 200))

        init() { cell.revealClock = clock }

        func layout(_ text: String, streaming: Bool = true, version: Int, id: String = "r",
                    context: TranscriptLayoutContext = TranscriptDrawnRevealTests.context) throws -> RowLayout {
            TranscriptLayoutBuilder.layout(.text(id: id, text: text, isStreaming: streaming), version: version,
                                           context: context, pieces: pieces, markdown: markdown)
        }

        func show(_ layout: RowLayout) {
            cell.setFrameSize(NSSize(width: TranscriptDrawnRevealTests.width, height: layout.height))
            cell.show(layout)
        }
    }

    @Test func aStreamedChunkFadesInAfterWhatWasShown() throws {
        let fixture = Fixture()
        let one = try fixture.layout(Self.first, version: 1)
        fixture.show(one)
        #expect(fixture.cell.revealPasses() == [.init(after: nil, through: nil, alpha: 1)], "the first show draws at once")
        let shownFrontier = one.revealFrontier(shown: { _ in true }, y: { $0 })

        fixture.show(try fixture.layout(Self.second, version: 2))
        let passes = fixture.cell.revealPasses()
        #expect(passes.count == 2)
        #expect(passes.first == .init(after: nil, through: shownFrontier, alpha: 1), "what was shown stays opaque")
        #expect(passes.last?.after == shownFrontier && passes.last?.alpha == 0)
        #expect(fixture.cell.isRevealing)

        fixture.clock.advance(by: .milliseconds(300))
        #expect(!fixture.cell.isRevealing)
        #expect(fixture.cell.revealPasses() == [.init(after: nil, through: nil, alpha: 1)])
    }

    @Test func theNewTextIsClearAtFirstAndDrawnOnceSettled() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, version: 1))
        let two = try fixture.layout(Self.second, version: 2)
        fixture.show(two)
        // The first line (shown before) and the last (the new paragraph), in cell points.
        let x = TranscriptDrawnCell.contentX(width: Self.width)
        var lines: [CGRect] = []
        for placed in two.pieces {
            for text in placed.layout.texts {
                let originX: Double = x + placed.origin.x + text.origin.x
                let originY: Double = placed.origin.y + text.origin.y
                for line in text.layout.lines {
                    lines.append(CGRect(x: originX + line.origin.x, y: originY + line.top,
                                        width: line.width, height: line.bottom - line.top))
                }
            }
        }
        let oldRect = try #require(lines.first), newRect = try #require(lines.last)
        #expect(oldRect.maxY <= newRect.minY)

        let start = try Self.render(fixture.cell)
        #expect(Self.ink(start, in: oldRect) > 0.5, "the shown text draws opaque")
        #expect(Self.ink(start, in: newRect) < 0.05, "the new text starts clear")

        fixture.clock.advance(by: .milliseconds(300))
        let settled = try Self.render(fixture.cell)
        #expect(Self.ink(settled, in: newRect) > 0.5, "the new text settles opaque")
    }

    /// The finish lands with the last chunk: it fades like any chunk, then the row draws exactly as laid out.
    @Test func theFinishFadesItsLastChunkThenDrawsAsLaidOut() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, version: 1))
        fixture.show(try fixture.layout(Self.second, streaming: false, version: 2))
        #expect(fixture.cell.isRevealing)
        fixture.clock.advance(by: .milliseconds(300))
        #expect(fixture.cell.revealPasses() == [.init(after: nil, through: nil, alpha: 1)])
        // A later version of the finished row (a context change elsewhere) adds nothing: it no longer streams.
        fixture.show(try fixture.layout(Self.second + " More.", streaming: false, version: 3))
        #expect(!fixture.cell.isRevealing)
    }

    @Test(arguments: [true, false]) func reduceMotionOrTheRevealOffDrawsAtOnce(_ reduceMotion: Bool) throws {
        let fixture = Fixture()
        if reduceMotion { fixture.cell.reduceMotion = true } else { fixture.cell.revealsStreaming = false }
        fixture.show(try fixture.layout(Self.first, version: 1))
        fixture.show(try fixture.layout(Self.second, version: 2))
        #expect(!fixture.cell.isRevealing)
        #expect(fixture.cell.revealPasses() == [.init(after: nil, through: nil, alpha: 1)])
    }

    @Test func turningMotionOffMidFadeShowsEverything() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, version: 1))
        fixture.show(try fixture.layout(Self.second, version: 2))
        #expect(fixture.cell.isRevealing)
        fixture.cell.reduceMotion = true
        #expect(!fixture.cell.isRevealing)
    }

    @Test func anotherRowOrWidthDrawsAtOnce() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, version: 1))
        fixture.show(try fixture.layout(Self.second, version: 2))
        #expect(fixture.cell.isRevealing)
        fixture.show(try fixture.layout(Self.second + " More.", version: 3, id: "other"))
        #expect(!fixture.cell.isRevealing, "a reused cell's new row never fades")

        fixture.show(try fixture.layout(Self.first, version: 1))
        var wider = Self.context
        wider.width = 700
        fixture.show(try fixture.layout(Self.second, version: 2, context: wider))
        #expect(!fixture.cell.isRevealing, "a resize relays out, it isn't new text")
    }

    /// An expansion toggled mid-fade moves the lines the bands were measured on: the show lands nothing and every
    /// band goes opaque (`revealLanding` nil); the same state again keeps them.
    @Test func anExpansionChangeMidFadeLandsNothing() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, version: 1))
        let two = try fixture.layout(Self.second, version: 2)
        fixture.show(two)
        try #require(fixture.cell.isRevealing)
        #expect(fixture.cell.revealLanding(of: two, expansion: ["fold": true], newRow: false) == nil)
        #expect(fixture.cell.revealLanding(of: two, expansion: fixture.cell.expansion, newRow: false)?.old == nil)
        fixture.cell.landReveal(nil)
        #expect(!fixture.cell.isRevealing)
    }

    @Test func forgettingTheRowStopsTheFade() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, version: 1))
        fixture.show(try fixture.layout(Self.second, version: 2))
        fixture.cell.forgetRow()
        #expect(!fixture.cell.isRevealing)
    }

    /// A non-streaming row's newer version (a tool finishing, a footer) draws at once.
    @Test func aRowThatWasntStreamingNeverFades() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, streaming: false, version: 1))
        fixture.show(try fixture.layout(Self.second, streaming: false, version: 2))
        #expect(!fixture.cell.isRevealing)
    }

    @Test func theDirtyRectStartsAtTheOldestFadingLine() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, version: 1))
        fixture.show(try fixture.layout(Self.second, version: 2))
        let top = try #require(fixture.cell.reveal.bands.first?.after.top)
        #expect(abs(Double(fixture.cell.revealDirtyRect.minY) - max(0, top)) < 0.5)
        #expect(fixture.cell.revealDirtyRect.maxY == fixture.cell.bounds.maxY)
    }

    // MARK: Frames (#981)

    static let third = second + "\n\nAnd a third one."

    /// The frame that finds the last band opaque is the one that has to draw it: frames can stop for longer than the
    /// fade (a hidden or occluded view, a busy main thread), leaving a barely visible one on screen.
    @Test func aFrameAfterTheLastBandEndedRedrawsItsLines() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, version: 1))
        fixture.show(try fixture.layout(Self.second, version: 2))
        let fading = fixture.cell.revealDirtyRect
        fixture.clock.advance(by: .seconds(60))

        #expect(fixture.cell.stepReveal() == fading)
        #expect(fixture.cell.reveal.bands.isEmpty)
        #expect(fixture.cell.revealLink == nil)
    }

    @Test func aFrameThatEndsAnOlderBandRedrawsItsLinesToo() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, version: 1))
        fixture.show(try fixture.layout(Self.second, version: 2))
        let oldest = fixture.cell.revealDirtyRect
        fixture.clock.advance(by: .milliseconds(100))
        fixture.show(try fixture.layout(Self.third, version: 3))
        try #require(fixture.cell.reveal.bands.count == 2)
        // Past the first band's end, within the second's.
        fixture.clock.advance(by: .seconds(Motion.toggleDuration - 0.05))

        let dirty = fixture.cell.stepReveal()
        #expect(fixture.cell.reveal.bands.count == 1)
        #expect(dirty.minY == oldest.minY, "the settled band's lines draw opaque")
        #expect(dirty.maxY == fixture.cell.bounds.maxY)
        #expect(fixture.cell.revealDirtyRect.minY > oldest.minY, "the next frame starts at the band still fading")
    }

    @Test func aFrameAfterASweepEndedRedrawsItsLines() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(Self.first, version: 1))
        let long = Self.first + String(repeating: "\n\nAnother paragraph.", count: 12)
        fixture.show(try fixture.layout(long, version: 2))
        try #require(fixture.cell.reveal.bands.first?.sweep != nil)
        let sweeping = fixture.cell.revealDirtyRect
        fixture.clock.advance(by: .seconds(60))

        #expect(fixture.cell.stepReveal() == sweeping)
        #expect(!fixture.cell.isRevealing)
    }

    /// A hidden view's link pauses: its first frame once shown again comes long after the fade.
    @Test func theFirstFrameAfterUnhidingRedrawsAndStopsTheLink() throws {
        let window = TestWindow(width: Self.width, height: 200)
        let fixture = Fixture()
        window.contentView?.addSubview(fixture.cell)
        fixture.show(try fixture.layout(Self.first, version: 1))
        fixture.show(try fixture.layout(Self.second, version: 2))
        let link = try #require(fixture.cell.revealLink)
        fixture.cell.isHidden = true
        fixture.clock.advance(by: .seconds(60))
        fixture.cell.isHidden = false
        fixture.cell.needsDisplay = false

        fixture.cell.revealFrame(link)
        #expect(fixture.cell.needsDisplay)
        #expect(fixture.cell.revealLink == nil)
    }

    @Test func leavingTheWindowMidFadeShowsEverythingOnReturn() throws {
        let window = TestWindow(width: Self.width, height: 200)
        let fixture = Fixture()
        window.contentView?.addSubview(fixture.cell)
        fixture.show(try fixture.layout(Self.first, version: 1))
        fixture.show(try fixture.layout(Self.second, version: 2))
        try #require(fixture.cell.revealLink != nil)
        fixture.cell.needsDisplay = false

        fixture.cell.removeFromSuperview()
        #expect(fixture.cell.revealLink == nil)

        window.contentView?.addSubview(fixture.cell)
        #expect(fixture.cell.needsDisplay, "never the faded frame it left with")
        #expect(!fixture.cell.isRevealing)
        #expect(fixture.cell.revealLink == nil)
    }

    // MARK: Pixels

    static func render(_ cell: TranscriptDrawnCell) throws -> NSBitmapImageRep {
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        return rep
    }

    /// The most opaque pixel in `rect` (cell points).
    static func ink(_ rep: NSBitmapImageRep, in rect: CGRect) -> Double {
        let scale = Double(rep.pixelsWide) / width
        var most = 0.0
        for y in stride(from: Int(rect.minY * scale), to: Int(rect.maxY * scale), by: 1) {
            for x in stride(from: Int(rect.minX * scale), to: Int(rect.maxX * scale), by: 1) {
                most = max(most, Double(rep.colorAt(x: x, y: y)?.alphaComponent ?? 0))
            }
        }
        return most
    }
}
#endif
