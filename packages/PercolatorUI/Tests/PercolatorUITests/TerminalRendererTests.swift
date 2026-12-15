import Foundation
import Testing
#if os(macOS)
import AppKit
import SwiftUI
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

    /// The parse runs on the feed worker (#642): the screen shows the bytes once it has drained, reset in order with them.
    @Test func fedBytesShowOnTheScreenAndResetClearsThemInOrder() async {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        renderer.feed(Data("hello\r\nworld".utf8))
        await renderer.drained()
        #expect(screen(renderer).prefix(2) == ["hello", "world"])
        renderer.reset()
        renderer.feed(Data("again".utf8))
        await renderer.drained()
        #expect(screen(renderer).first == "again")
        #expect(!screen(renderer).contains("world"))
    }

    /// A program's BEL rings the app beep (`SystemBeep`, silent under tests: #883); the interval rule is `TerminalBell`'s.
    @Test func aBellRingsTheAppBeep() async {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        var rings = 0
        renderer.ring = { rings += 1 }
        renderer.feed(Data("a\u{7}".utf8))
        await renderer.drained()
        #expect(await waitFor { rings > 0 })
    }

    /// The session's loop waits on the renderer's room (#642): a small backlog never holds it.
    @Test func aSmallBacklogLeavesRoom() async {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        renderer.feed(Data("short".utf8))
        await renderer.waitForRoom()
        await renderer.drained()
        #expect(screen(renderer).first == "short")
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
        await renderer.drained()
        try await Task.sleep(for: .milliseconds(100))
        #expect(input.isEmpty)

        renderer.feed(queries)
        _ = await waitFor { input.count >= 3 }
        let answers = input.joined()
        #expect(answers.contains("\u{1B}[?65;"))
        #expect(answers.contains("SwiftTerm"))
        #expect(answers.contains("2026;"))
    }

    /// The renderer reaches SwiftTerm's `Terminal` through a status query parsed as replay (`capture`): its answer never
    /// reaches the program, and the screen stays blank.
    @Test func reachingTheTerminalSendsAndShowsNothing() async throws {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        var input: [String] = []
        renderer.onInput = { input.append(String(decoding: $0, as: UTF8.self)) }
        await renderer.drained()
        try await Task.sleep(for: .milliseconds(100))
        #expect(input.isEmpty)
        #expect(screen(renderer).allSatisfy { $0.isEmpty })
    }

    /// The replay parse runs on the feed worker while main keeps making mouse and focus reports (#642 review): only what
    /// the worker's parse sends is dropped while a replay parses; a report from main goes through.
    @Test func whileAReplayParsesOnlyTheWorkersAnswersAreDropped() async {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        await renderer.drained()
        var input: [String] = []
        renderer.onInput = { input.append(String(decoding: $0, as: UTF8.self)) }
        renderer.replaying.value.withLock { $0 = true }
        renderer.sendAsTerminal(Array("click".utf8))
        await SendFromThread(renderer).send("answer")
        renderer.replaying.value.withLock { $0 = false }
        _ = await waitFor { !input.isEmpty }
        #expect(input == ["click"])
    }

    /// With a 198+ daemon (#1386) its mirror answers: live queries get no answer from the renderer either.
    @Test func whileTheDaemonAnswersLiveQueriesGetNoAnswerHere() async throws {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        await renderer.drained()
        var input: [String] = []
        renderer.onInput = { input.append(String(decoding: $0, as: UTF8.self)) }
        renderer.setDaemonAnswersQueries(true)
        renderer.feed(Data("\u{1B}[c\u{1B}[>0q\u{1B}[?2026$p\u{1B}[5n\u{1B}[6n\u{1B}]11;?\u{7}".utf8))
        await renderer.drained()
        #expect(await staysFalse(for: .milliseconds(100)) { !input.isEmpty }, "sent \(input)")

        // An older daemon again: the renderer answers.
        renderer.setDaemonAnswersQueries(false)
        renderer.feed(Data("\u{1B}[5n".utf8))
        #expect(await waitFor { input.joined().contains("\u{1B}[0n") })
    }

    /// Only the worker's answers are dropped: mouse, focus and key reports made on main still go (#1386).
    @Test func whileTheDaemonAnswersReportsFromMainStillGo() async {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        await renderer.drained()
        var input: [String] = []
        renderer.onInput = { input.append(String(decoding: $0, as: UTF8.self)) }
        renderer.setDaemonAnswersQueries(true)
        renderer.sendAsTerminal(Array("click".utf8))
        await SendFromThread(renderer).send("answer")
        renderer.send(source: renderer, data: ArraySlice(Array("ls\r".utf8)))
        _ = await waitFor { input.count >= 2 }
        #expect(input == ["click", "ls\r"])
    }

    /// The daemon pushes colour scheme changes (997) itself on `terminal.theme`: the renderer stays silent.
    @Test func whileTheDaemonAnswersThemeChangesPushNothing() async {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        var input: [String] = []
        renderer.onInput = { input.append(String(decoding: $0, as: UTF8.self)) }
        renderer.setDaemonAnswersQueries(true)
        renderer.feed(Data("\u{1B}[?2031h".utf8))
        await renderer.drained()
        renderer.apply(theme: .system(.light))
        renderer.apply(theme: .system(.dark))
        #expect(await staysFalse(for: .milliseconds(100)) { !input.isEmpty }, "sent \(input)")
        renderer.setDaemonAnswersQueries(false)
        renderer.apply(theme: .system(.light))
        #expect(await waitFor { input.joined().contains("997;2") })
    }

    /// Calls the renderer's nonisolated terminal `send` from a plain thread, as the feed worker's parse does.
    private struct SendFromThread: @unchecked Sendable {
        let renderer: SwiftTermRenderer
        init(_ renderer: SwiftTermRenderer) { self.renderer = renderer }

        func send(_ text: String) async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                Thread.detachNewThread {
                    renderer.sendAsTerminal(Array(text.utf8))
                    continuation.resume()
                }
            }
        }
    }

    /// A replay that turns mouse reporting on and asks for status, cursor and window-size reports sends nothing.
    @Test func replayedBytesSendNothingEvenWithMouseReportingOn() async throws {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        var input: [String] = []
        renderer.onInput = { input.append(String(decoding: $0, as: UTF8.self)) }
        renderer.feedReplay(Data("\u{1B}[?1003h\u{1B}[?1006h\u{1B}[5n\u{1B}[6n\u{1B}[14t\u{1B}[16t".utf8))
        await renderer.drained()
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

    /// The point (top-left origin, like SwiftUI's hover) at the centre of a cell.
    private func point(col: Int, row: Int, in renderer: SwiftTermRenderer) -> CGPoint {
        let dimensions = renderer.terminalDimensions
        let optimal = renderer.getOptimalFrameSize()
        let cell = CGSize(width: renderer.bounds.width / CGFloat(dimensions.cols), height: optimal.height / CGFloat(dimensions.rows))
        return CGPoint(x: (CGFloat(col) + 0.5) * cell.width, y: (CGFloat(row) + 0.5) * cell.height)
    }

    /// The pointer over a link shows where it goes (#535): an OSC 8 link's target, not its text, in ASCII; a link found in
    /// plain text too; nothing over plain text or a link the terminal never opens. A raw non-ASCII OSC 8 target (SwiftTerm
    /// links it since 1.99.6) shows encoded the same as its ASCII spelling: the homograph host as punycode, the RLO escaped.
    @Test func overAWebLinkTheDestinationShowsEncoded() async {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        renderer.feed(Data((
            "\u{1B}]8;;https://xn--pple-43d.com/%E2%80%AEx\u{1B}\\apple.com\u{1B}]8;;\u{1B}\\ plain\r\n"
                + "see https://example.com/y\r\n"
                + "\u{1B}]8;;file:///etc/passwd\u{1B}\\notes\u{1B}]8;;\u{1B}\\\r\n"
                + "\u{1B}]8;;https://аpple.com/\u{202E}x\u{1B}\\raw\u{1B}]8;;\u{1B}\\"
        ).utf8))
        await renderer.drained()
        #expect(renderer.linkDestination(at: point(col: 1, row: 3, in: renderer)) == "https://xn--pple-43d.com/%E2%80%AEx")
        #expect(renderer.linkDestination(at: point(col: 2, row: 0, in: renderer)) == "https://xn--pple-43d.com/%E2%80%AEx")
        #expect(renderer.linkDestination(at: point(col: 12, row: 0, in: renderer)) == nil)
        #expect(renderer.linkDestination(at: point(col: 8, row: 1, in: renderer)) == "https://example.com/y")
        #expect(renderer.linkDestination(at: point(col: 1, row: 1, in: renderer)) == nil)
        #expect(renderer.linkDestination(at: point(col: 1, row: 2, in: renderer)) == nil)
        #expect(renderer.linkDestination(at: CGPoint(x: -5, y: -5)) == nil)
        #expect(renderer.linkDestination(at: CGPoint(x: 5_000, y: 5_000)) == nil)
    }

    /// The bubble shows the whole destination: a long one wraps within the pane instead of being truncated.
    @Test func theLinkBubbleWrapsALongDestination() {
        func size(_ destination: String) -> CGSize {
            let host = NSHostingView(rootView: LinkDestinationBubble(destination: destination).frame(width: 240, alignment: .leading))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize
        }
        let short = size("https://example.com/")
        let long = size("https://example.com/" + String(repeating: "segment/", count: 30))
        #expect(long.width <= 240)
        #expect(long.height > short.height * 3, "short \(short), long \(long)")
    }

    /// Moves within one cell answer from the last lookup; another cell asks the terminal again.
    /// A point past the last column (the strip a pane width leaves beyond whole cells) is no cell: it must not wrap onto
    /// the next row's link.
    @Test(arguments: [640.0, 643.0, 647.0])
    func pastTheLastColumnIsNoLink(width: Double) async {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: width, height: 400))
        renderer.feed(Data("plain\r\nhttps://example.com/next".utf8))
        await renderer.drained()
        let row0 = point(col: 0, row: 0, in: renderer)
        #expect(renderer.linkDestination(at: CGPoint(x: width - 0.5, y: row0.y)) == nil)
        #expect(renderer.linkDestination(at: point(col: 3, row: 1, in: renderer)) == "https://example.com/next")
    }

    /// New output, a scroll or a resize tells the link bubble to look again.
    @Test func screenChangesAreReported() {
        let renderer = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        var changes = 0
        renderer.onScreenChange = { changes += 1 }
        renderer.rangeChanged(source: renderer, startY: 0, endY: 1)
        renderer.scrolled(source: renderer, position: 0.5)
        renderer.sizeChanged(source: renderer, newCols: 90, newRows: 30)
        #expect(changes == 3)
        #expect(renderer.notifyUpdateChanges)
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
        window.isReleasedWhenClosed = false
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
