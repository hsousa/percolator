import Foundation
import Testing
#if os(macOS)
import AppKit
#endif
@testable import PercolatorUI

@Suite struct TerminalRendererTests {
    @Test func onlyWebLinksOpen() {
        #expect(TerminalLinks.url(from: "https://example.com/a")?.absoluteString == "https://example.com/a")
        #expect(TerminalLinks.url(from: "HTTP://example.com") != nil)
        #expect(TerminalLinks.url(from: "file:///etc/passwd") == nil)
        #expect(TerminalLinks.url(from: "x-apple.systempreferences:") == nil)
        #expect(TerminalLinks.url(from: "not a url") == nil)
    }

    @Test func theBellRingsAtMostOncePerInterval() {
        var bell = TerminalBell(minimumInterval: .milliseconds(500))
        let start = ContinuousClock.now
        let rings = [0, 100, 499, 500, 700, 1_200].map { bell.shouldRing(at: start + .milliseconds($0)) }
        #expect(rings == [true, false, false, true, false, true])
    }

    @Test func sizeFilterDropsEmptyAndRepeatedSizes() {
        var filter = TerminalSizeFilter()
        let sent = [(0, 24), (80, 24), (80, 24), (100, 24), (100, 0)].map { filter.shouldSend(cols: $0.0, rows: $0.1) }
        #expect(sent == [false, true, false, true, false])
    }
}

#if os(macOS)
/// The SwiftTerm view off screen (no window): bytes in, screen text out.
@MainActor
@Suite struct SwiftTermRendererTests {
    private func screen(_ renderer: SwiftTermRenderer) -> [String] {
        (renderer.accessibilityValue() as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// The UI tests find the terminal by this identifier and read its screen text, so both must be on the same element.
    @Test func theViewCarryingTheScreenTextIsTheTerminalSurface() {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        #expect(renderer.accessibilityIdentifier() == "terminal-surface")
        #expect(renderer.isAccessibilityElement())
    }

    @Test func fedBytesShowOnTheScreenAndResetClearsThemInOrder() {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        renderer.feed(Data("hello\r\nworld".utf8))
        #expect(screen(renderer).prefix(2) == ["hello", "world"])
        renderer.reset()
        renderer.feed(Data("again".utf8))
        #expect(screen(renderer).first == "again")
        #expect(!screen(renderer).contains("world"))
    }

    @Test func keystrokesAndSizeChangesGoToTheSessionOnce() {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        var input: [String] = []
        var sizes: [String] = []
        renderer.onInput = { input.append(String(decoding: $0, as: UTF8.self)) }
        renderer.onResize = { sizes.append("\($0)x\($1)") }
        renderer.send(source: renderer, data: ArraySlice(Array("ls\r".utf8)))
        renderer.sizeChanged(source: renderer, newCols: 90, newRows: 30)
        renderer.sizeChanged(source: renderer, newCols: 90, newRows: 30)
        renderer.sizeChanged(source: renderer, newCols: 0, newRows: 30)
        #expect(input == ["ls\r"])
        #expect(sizes == ["90x30"])
    }

    @Test func aTerminalProgramGetsNoClipboard() {
        let renderer = SwiftTermRenderer(frame: .zero)
        let before = NSPasteboard.general.changeCount
        renderer.clipboardCopy(source: renderer, content: Data("injected".utf8))
        #expect(NSPasteboard.general.changeCount == before)
        #expect(renderer.clipboardRead(source: renderer) == nil)
        #expect(renderer.kittyClipboardCapabilities(source: renderer).isEmpty)
    }
}
#endif
