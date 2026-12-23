#if os(macOS)
import AppKit
import Testing
@testable import PercolatorUI

/// The conformance fixtures against the SwiftTerm renderer (#336), on macOS: the iOS app shares the class (#443), and package tests run on macOS only.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalConformanceTests {
    @Test(arguments: TerminalFixtures.all)
    func macRenderer(_ testCase: TerminalConformanceCase) async {
        await TerminalConformanceRunner.run(testCase, with: MacSwiftTermDriver())
    }

    @Test func theDriverMakesAndResizesToTheAskedGrid() {
        let driver = MacSwiftTermDriver()
        let renderer = driver.make(cols: 40, rows: 10)
        #expect(renderer.gridSize == (40, 10))
        driver.resize(renderer, cols: 30, rows: 8)
        #expect(renderer.gridSize == (30, 8))
    }
}

/// Sizes the view by its frame (the window-resize path), found on a scratch view with the same font: the engine's own
/// `resize(cols:rows:)` soft-resets and is never what a window does.
@MainActor
struct MacSwiftTermDriver: TerminalConformanceDriver {
    func make(cols: Int, rows: Int) -> SwiftTermRenderer {
        let renderer = SwiftTermRenderer(frame: .zero)
        renderer.setFrameSize(Self.frameSize(cols: cols, rows: rows, font: renderer.font))
        return renderer
    }

    func resize(_ renderer: SwiftTermRenderer, cols: Int, rows: Int) {
        renderer.setFrameSize(Self.frameSize(cols: cols, rows: rows, font: renderer.font))
    }

    private struct Grid: Hashable {
        let cols: Int
        let rows: Int
        let font: NSFont
    }

    /// Each grid's frame, searched once: the search resizes a real terminal ~25 times, and most cases share a grid (#1543).
    private static var frameSizes: [Grid: CGSize] = [:]

    static func frameSize(cols: Int, rows: Int, font: NSFont) -> CGSize {
        let grid = Grid(cols: cols, rows: rows, font: font)
        if let known = frameSizes[grid] { return known }
        let size = searchFrameSize(cols: cols, rows: rows, font: font)
        frameSizes[grid] = size
        return size
    }

    /// The smallest frame whose grid is `cols`×`rows` (grid size grows with the frame: binary search per axis).
    private static func searchFrameSize(cols: Int, rows: Int, font: NSFont) -> CGSize {
        let scratch = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 4_000, height: 4_000))
        scratch.font = font
        func smallest(_ count: Int, _ measure: (CGFloat) -> Int) -> CGFloat {
            var low: CGFloat = 1
            var high: CGFloat = 4_000
            while high - low > 0.5 {
                let mid = ((low + high) / 2).rounded(.down)
                if measure(mid) >= count { high = mid } else { low = mid + 1 }
            }
            return high
        }
        let width = smallest(cols) { width in
            scratch.setFrameSize(CGSize(width: width, height: 4_000))
            return scratch.gridSize.cols
        }
        let height = smallest(rows) { height in
            scratch.setFrameSize(CGSize(width: width, height: height))
            return scratch.gridSize.rows
        }
        return CGSize(width: width, height: height)
    }
}
#endif
