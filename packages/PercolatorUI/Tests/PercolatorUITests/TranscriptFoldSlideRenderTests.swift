#if os(macOS)
import AppKit
import Testing
@testable import PercolatorUI

/// #1508: a turn fold's change in a real table: the rows are laid out and in their places before it plays, and its
/// last frame is what they draw, so nothing jumps when it ends.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptFoldSlideRenderTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Model = TranscriptRenderTests.Model
    typealias F = TurnFoldingTests

    /// `steps` calls and replies fold under the prompt; the answer follows, and a next turn.
    static func probe(steps: Int) async throws -> (Probe, TranscriptTableCoordinator) {
        var rows = [F.prompt("u")]
        for step in 0 ..< steps {
            rows.append(.text(id: "m\(step)", text: "Step \(step): " + String(repeating: "words that wrap ", count: 12), isStreaming: false))
            rows.append(F.tool("t\(step)"))
        }
        rows.append(.text(id: "answer", text: String(repeating: "The answer, in full. ", count: 20), isStreaming: false))
        rows += [F.prompt("v"), .text(id: "last", text: String(repeating: "Another. ", count: 400), isStreaming: false)]
        let model = Model(rows, hasMore: false)
        model.foldsTurns = true
        let probe = await Probe(model)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = false
        coordinator.core.foldBudget = .seconds(10)  // a loaded machine misses the app's, and rows land mid-slide (#1520)
        await probe.scroll(to: 0)
        await probe.settle { !coordinator.hasPendingLandings }
        return (probe, coordinator)
    }

    static func picture(_ table: NSTableView, _ rect: NSRect) throws -> NSBitmapImageRep {
        let image = try #require(table.bitmapImageRepForCachingDisplay(in: rect))
        table.cacheDisplay(in: rect, to: image)
        return image
    }

    /// The share of pixels that differ visibly.
    static func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Double {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return 1 }
        var differing = 0, count = 0
        for y in stride(from: 0, to: a.pixelsHigh, by: 2) {
            // `colorAt` makes an `NSColor` per pixel: only for pixel rows that aren't the same bytes (#1543).
            if sameBytes(a, b, row: y) {
                count += (a.pixelsWide + 1) / 2
                continue
            }
            for x in stride(from: 0, to: a.pixelsWide, by: 2) {
                count += 1
                guard let p = a.colorAt(x: x, y: y), let q = b.colorAt(x: x, y: y) else { continue }
                if abs(p.alphaComponent - q.alphaComponent) > 0.2 || abs(p.redComponent - q.redComponent) > 0.2 { differing += 1 }
            }
        }
        return Double(differing) / Double(max(count, 1))
    }

    private static func sameBytes(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, row: Int) -> Bool {
        guard a.bitsPerPixel == b.bitsPerPixel, a.bitmapFormat == b.bitmapFormat, !a.isPlanar, !b.isPlanar,
              let first = a.bitmapData, let second = b.bitmapData else { return false }
        return memcmp(first + row * a.bytesPerRow, second + row * b.bytesPerRow, a.pixelsWide * a.bitsPerPixel / 8) == 0
    }

    /// Short and taller than the view, opened then closed.
    @Test(arguments: [1, 30]) func theLastFrameIsWhatTheRowsDraw(steps: Int) async throws {
        let (probe, coordinator) = try await Self.probe(steps: steps)
        let table = try #require(probe.table)
        let top = coordinator.visibleTop
        for opens in [true, false] {
            coordinator.rowState.toggle("turn-fold-u", default: false)
            let view = try #require(coordinator.foldSlide, "nothing plays")
            #expect(view.slide.opens == opens)
            #expect(coordinator.items.indices.allSatisfy { index in
                guard case .row = coordinator.items[index] else { return true }
                if case .drawn = coordinator.kind(ofItem: index) { return true }
                return false
            }, "a row shows before it is laid out")
            #expect(coordinator.visibleTop == top, "the view scrolled")
            view.uncovered.frame = view.slide.uncovered(ended: true)
            view.closed.frame = view.slide.moved(ended: true)
            let played = try Self.picture(table, view.slide.strip)
            coordinator.endFoldSlide()
            #expect(coordinator.foldSlide == nil && view.superview == nil)
            let drawn = try Self.picture(table, view.slide.strip)
            let difference = Self.difference(played, drawn)
            #expect(difference < 0.002, "the last frame isn't the rows: \(difference)")
            await probe.settle()
            #expect(try Self.difference(drawn, Self.picture(table, view.slide.strip)) < 0.002, "the rows moved after it")
            #expect(coordinator.geometryMismatches().isEmpty)
        }
    }

    /// It ends by itself, its rows showing again; a second toggle meanwhile ends the first.
    @Test func itEndsAndNeverStacks() async throws {
        let (probe, coordinator) = try await Self.probe(steps: 3)
        let table = try #require(probe.table)
        coordinator.rowState.toggle("turn-fold-u", default: false)
        coordinator.rowState.toggle("turn-fold-u", default: false)
        #expect(table.subviews.filter { $0 is TranscriptFoldSlideView }.count == 1)
        await probe.settle { coordinator.foldSlide == nil }
        #expect(!table.subviews.contains { $0 is TranscriptFoldSlideView })
        var hidden = 0
        table.enumerateAvailableRowViews { view, _ in if view.alphaValue < 1 { hidden += 1 } }
        #expect(hidden == 0)
    }

    /// Closed at the document's end, the fold's line stays where it was clicked (#913's padding).
    @Test func closingAtTheEndKeepsTheLineInPlace() async throws {
        let model = Model([F.prompt("u")] + (0 ..< 30).map { F.tool("t\($0)") } + [F.reply("r")], hasMore: false)
        model.foldsTurns = true
        let probe = await Probe(model)
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        coordinator.rowState.toggle("turn-fold-u", default: false)
        await probe.settle { coordinator.foldSlide == nil && !coordinator.hasPendingLandings }
        let row = try #require(coordinator.tableRow(forID: "turn-fold-u"))
        await probe.scroll(to: Double(table.rect(ofRow: row).minY))
        let before = Double(table.rect(ofRow: row).minY) - coordinator.visibleTop
        coordinator.rowState.toggle("turn-fold-u", default: false)
        let after = Double(table.rect(ofRow: row).minY) - coordinator.visibleTop
        #expect(abs(after - before) < 0.5, "\(before) → \(after), padding \(coordinator.bottomPadding), top \(coordinator.visibleTop), end \(coordinator.bottomOffset)")
    }
}
#endif
