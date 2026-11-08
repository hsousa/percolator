import Foundation
import Testing
#if os(macOS)
import AppKit
#endif
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TerminalRendererTests {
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
@Suite(.timeLimit(.minutes(1))) struct SwiftTermRendererTests {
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

    /// SwiftTerm answers terminal queries (DA1, DECRQM, XTVERSION) through `send`. Live output gets its answers; replayed
    /// scrollback must not, or the shell running today reads them as typed input (#100).
    @Test func liveQueriesAreAnsweredButReplayedOnesAreNot() async throws {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        var input: [String] = []
        renderer.onInput = { input.append(String(decoding: $0, as: UTF8.self)) }
        let queries = Data("\u{1B}[c\u{1B}[>0q\u{1B}[?2026$p".utf8)

        renderer.feedReplay(queries)
        try await Task.sleep(for: .milliseconds(100))
        #expect(input.isEmpty)

        renderer.feed(queries)
        for _ in 0 ..< 50 where input.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        let answers = input.joined()
        #expect(answers.contains("\u{1B}[?65;"))
        #expect(answers.contains("SwiftTerm"))
        #expect(answers.contains("2026;"))
    }

    /// A replay that turns mouse reporting on and asks for status, cursor and window-size reports sends nothing.
    @Test func replayedBytesSendNothingEvenWithMouseReportingOn() async throws {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        var input: [String] = []
        renderer.onInput = { input.append(String(decoding: $0, as: UTF8.self)) }
        renderer.feedReplay(Data("\u{1B}[?1003h\u{1B}[?1006h\u{1B}[5n\u{1B}[6n\u{1B}[14t\u{1B}[16t".utf8))
        try await Task.sleep(for: .milliseconds(100))
        #expect(input.isEmpty)
    }

    @Test func aTerminalProgramGetsNoClipboard() {
        let renderer = SwiftTermRenderer(frame: .zero)
        let before = NSPasteboard.general.changeCount
        renderer.clipboardCopy(source: renderer, content: Data("injected".utf8))
        #expect(NSPasteboard.general.changeCount == before)
        #expect(renderer.clipboardRead(source: renderer) == nil)
        #expect(renderer.kittyClipboardCapabilities(source: renderer).isEmpty)
    }

    /// SwiftTerm only activates a link on ⌘-click (`linkHighlightMode` `.hoverWithModifier`), so ⌘ is the terminal's
    /// activation gesture, not a flip: the handler always gets `commandDown: false` (the setting's primary target).
    @Test func aClickedWebLinkGoesToTheHandlerAsAPlainClick() {
        let renderer = SwiftTermRenderer(frame: .zero)
        var got: [(URL, Bool)] = []
        renderer.onOpenLink = { got.append(($0, $1)) }
        renderer.requestOpenLink(source: renderer, link: "https://example.com/a", params: [:])
        #expect(got.map(\.0) == [URL(string: "https://example.com/a")!])
        #expect(got.map(\.1) == [false])
    }

    @Test func linksThatAreNotWebLinksNeverReachTheHandler() {
        let renderer = SwiftTermRenderer(frame: .zero)
        var got: [URL] = []
        renderer.onOpenLink = { url, _ in got.append(url) }
        for link in ["file:///etc/passwd", "x-apple.systempreferences:", "not a url", ""] {
            renderer.requestOpenLink(source: renderer, link: link, params: [:])
        }
        #expect(got.isEmpty)
    }

    @Test func aWebLinkWithoutAHandlerGoesToTheSystemOpener() {
        let renderer = SwiftTermRenderer(frame: .zero)
        var opened: [URL] = []
        renderer.openExternally = { opened.append($0) }
        renderer.requestOpenLink(source: renderer, link: "https://example.com/a", params: [:])
        renderer.requestOpenLink(source: renderer, link: "file:///etc/passwd", params: [:])
        #expect(opened == [URL(string: "https://example.com/a")!])
    }

    @Test func aHandlerReplacesTheSystemOpener() {
        let renderer = SwiftTermRenderer(frame: .zero)
        var opened: [URL] = []
        var handled: [URL] = []
        renderer.openExternally = { opened.append($0) }
        renderer.onOpenLink = { url, _ in handled.append(url) }
        renderer.requestOpenLink(source: renderer, link: "https://example.com/a", params: [:])
        #expect(opened.isEmpty)
        #expect(handled == [URL(string: "https://example.com/a")!])
    }
}
#endif

#if os(macOS)
import PercolatorProtocol
import SwiftTerm

/// The daemon's mode reset (written before a restored or restarted program) against SwiftTerm's own terminal: whatever a
/// dead TUI left on in the replayed scrollback is off afterwards, so the new shell gets plain keys and no mouse reports.
@Suite(.timeLimit(.minutes(1))) struct TerminalModeResetTests {
    private final class Host: TerminalDelegate {
        var sent: [UInt8] = []
        func send(source: Terminal, data: ArraySlice<UInt8>) { sent.append(contentsOf: data) }
    }

    private func feed(_ terminal: Terminal, _ text: String) {
        terminal.terminalLock.withLock { terminal.feed(text: text) }
    }

    @Test func turnsOffWhatADeadTUILeftOn() {
        let host = Host()
        let terminal = Terminal(delegate: host, options: TerminalOptions(cols: 80, rows: 24))
        // What `claude` had turned on when the daemon restarted under it (from a real scrollback file).
        feed(terminal, "$ claude\r\n\u{1B}[?1049h\u{1B}[?1004h\u{1B}[?2004h\u{1B}[?1h\u{1B}=\u{1B}[?25l\u{1B}[<u\u{1B}[>5u\u{1B}[>4;2m"
            + "\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1003h\u{1B}[?1006h\u{1B}[3;5Hclaude screen")
        #expect(terminal.isCurrentBufferAlternate)
        #expect(terminal.mouseMode != .off)
        #expect(!terminal.keyboardEnhancementFlags.isEmpty)
        #expect(terminal.bracketedPasteMode)
        #expect(terminal.applicationCursor)

        host.sent = [] // SwiftTerm reports focus as soon as 1004 turns on.
        feed(terminal, TerminalModeReset.sequence + "\r\n[restored]\r\n% ")
        #expect(!terminal.isCurrentBufferAlternate)
        #expect(terminal.mouseMode == .off)
        #expect(terminal.keyboardEnhancementFlags.isEmpty)
        #expect(!terminal.bracketedPasteMode)
        #expect(!terminal.applicationCursor)
        // The normal screen keeps what was there before the TUI, and the reset itself asks nothing.
        let screen = terminal.terminalLock.withLock { (0 ..< 4).map { terminal.getLine(row: $0)?.translateToString(trimRight: true) ?? "" } }
        #expect(screen.contains("$ claude"))
        #expect(screen.contains("[restored]"))
        #expect(host.sent.isEmpty)
    }
}
#endif

#if os(macOS)
/// First-responder behaviour of the renderer inside a real window (restore on appear, reporting gains).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SwiftTermRendererFocusTests {
    private final class Counter { var gains = 0 }

    private func host(wantsFocus: Bool) -> (NSWindow, SwiftTermRenderer, Counter) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        let counter = Counter()
        let renderer = SwiftTermRenderer(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        renderer.wantsFocus = wantsFocus
        renderer.onFocusGained = { counter.gains += 1 }
        window.contentView = renderer
        return (window, renderer, counter)
    }

    /// The observer hops to the main actor before calling back: let that hop run.
    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }

    @Test func aRendererThatWantsFocusBecomesFirstResponderWhenItJoinsAWindow() async {
        let (window, renderer, counter) = host(wantsFocus: true)
        #expect(window.firstResponder === renderer)
        await settle()
        #expect(counter.gains == 1)
    }

    @Test func aRendererThatDoesNotWantFocusLeavesTheResponderAlone() async {
        let (window, renderer, counter) = host(wantsFocus: false)
        #expect(window.firstResponder !== renderer)
        await settle()
        #expect(counter.gains == 0)
    }

    @Test func becomingFirstResponderReportsAndAnotherViewDoesNot() async {
        let (window, renderer, counter) = host(wantsFocus: false)
        let other = NSTextField(frame: .zero)
        window.contentView?.addSubview(other)
        window.makeFirstResponder(other)
        await settle()
        #expect(counter.gains == 0)
        window.makeFirstResponder(renderer)
        await settle()
        #expect(counter.gains == 1)
    }

    @Test func afterLeavingTheWindowFocusChangesAreNoLongerReported() async {
        let (window, renderer, counter) = host(wantsFocus: false)
        renderer.removeFromSuperview()
        window.contentView = NSView()
        window.makeFirstResponder(renderer)
        await settle()
        #expect(counter.gains == 0)
    }
}
#endif
