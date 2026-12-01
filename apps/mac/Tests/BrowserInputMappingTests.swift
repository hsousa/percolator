import AppKit
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #323: native event fields → host input descriptions.
@Suite(.timeLimit(.minutes(1))) struct BrowserInputMappingTests {
    typealias Map = BrowserInputMapping
    static let pane = CGSize(width: 200, height: 100)

    /// #374: a mouse's back/forward buttons (`NSEvent.buttonNumber` 3/4) are history steps, never page buttons.
    @Test func mouseBackAndForwardButtonsAreHistorySteps() {
        #expect(Map.historyStep(buttonNumber: 3) == .back)
        #expect(Map.historyStep(buttonNumber: 4) == .forward)
        for other in [-1, 0, 1, 2, 5, 6, 31] { #expect(Map.historyStep(buttonNumber: other) == nil, "button \(other)") }
    }

    /// A navigation swipe (`NSEvent` type swipe: three-finger swipe, mouse utilities' Back/Forward such as SteerMouse's
    /// "System Control: Back"): left (deltaX > 0) = back, right = forward, as Chrome.
    @Test func navigationSwipesAreHistorySteps() {
        #expect(Map.historyStep(swipeDeltaX: 1) == .back)
        #expect(Map.historyStep(swipeDeltaX: -1) == .forward)
        for other: CGFloat in [0, 0.5, -0.5, 0.2, .nan] { #expect(Map.historyStep(swipeDeltaX: other) == nil, "\(other)") }
    }

    /// A mouse step goes out only when the tab can take it (the toolbar button would be enabled): otherwise a press would
    /// still take the tab from a driving agent or show a refusal.
    @Test func aHistoryStepNeedsTheTabsHistory() {
        let id = BrowserTabID(host: HostID(rawValue: "h"), local: "b")
        let both = BrowserTab(id: id, url: "http://a/", canGoBack: true, canGoForward: true)
        let none = BrowserTab(id: id, url: "http://a/")
        #expect(BrowserHistoryStep.back.isPossible(in: both) && BrowserHistoryStep.forward.isPossible(in: both))
        #expect(!BrowserHistoryStep.back.isPossible(in: none) && !BrowserHistoryStep.forward.isPossible(in: none))
        #expect(!BrowserHistoryStep.back.isPossible(in: nil), "no tab (gone, or not in the session yet)")
    }

    @Test func modifiersMapToTheHostMask() {
        #expect(Map.mods([]) == 0)
        #expect(Map.mods(.shift) == 1 && Map.mods(.control) == 2 && Map.mods(.option) == 4 && Map.mods(.command) == 8)
        #expect(Map.mods([.shift, .command, .capsLock, .function]) == 25, "Caps Lock on = 16 (#373), Fn has no bit")
    }

    /// #373: a flagsChanged as its key: down while its flag is set (Chromium's reading of the same event).
    @Test func modifierKeys() throws {
        #expect(Map.modifierKey(code: 0x38, flags: .shift) == .key(try .init(down: true, code: 0x38, mods: 1)))
        #expect(Map.modifierKey(code: 0x38, flags: []) == .key(try .init(down: false, code: 0x38)))
        #expect(Map.modifierKey(code: 0x3C, flags: [.shift, .command]) == .key(try .init(down: true, code: 0x3C, mods: 9)),
                "right ⇧ with ⌘ held")
        #expect(Map.modifierKey(code: 0x38, flags: .shift) == .key(try .init(down: true, code: 0x38, mods: 1)),
                "one ⇧ let go while the other is held: still down, as Chromium reads it")
        #expect(Map.modifierKey(code: 0x37, flags: .command) == .key(try .init(down: true, code: 0x37, mods: 8)))
        #expect(Map.modifierKey(code: 0x36, flags: []) == .key(try .init(down: false, code: 0x36)))
        #expect(Map.modifierKey(code: 0x3A, flags: .option) == .key(try .init(down: true, code: 0x3A, mods: 4)))
        #expect(Map.modifierKey(code: 0x3E, flags: .control) == .key(try .init(down: true, code: 0x3E, mods: 2)))
        #expect(Map.modifierKey(code: 0x39, flags: .capsLock) == .key(try .init(down: true, code: 0x39, mods: 16)), "Caps Lock on")
        #expect(Map.modifierKey(code: 0x39, flags: []) == .key(try .init(down: false, code: 0x39)), "Caps Lock off")
        #expect(Map.modifierKey(code: 0x3F, flags: .function) == nil, "Fn")
        #expect(Map.modifierKey(code: 0, flags: .shift) == nil, "not a modifier key")
    }

    @Test func pointsAreTopLeftAndPinnedToThePane() {
        #expect(Map.panePoint(CGPoint(x: 10, y: 90), in: Self.pane) == (10, 10))
        #expect(Map.panePoint(CGPoint(x: -5, y: 120), in: Self.pane) == (0, 0))
        #expect(Map.panePoint(CGPoint(x: 250, y: -3), in: Self.pane) == (200, 100))
    }

    @Test func mouseEvents() throws {
        #expect(Map.mouse(.down, button: .left, at: CGPoint(x: 10, y: 90), in: Self.pane, clicks: 2, flags: .shift)
            == .mouse(try .init(phase: .down, x: 10, y: 10, clicks: 2, mods: 1)))
        #expect(Map.mouse(.move, button: .left, at: CGPoint(x: 1, y: 1), in: Self.pane, clicks: 0, flags: [])
            == .mouse(try .init(phase: .move, x: 1, y: 99)), "a move's click count 0 becomes 1")
        #expect(Map.mouse(.up, button: .right, at: .zero, in: Self.pane, clicks: 7, flags: [])
            == .mouse(try .init(phase: .up, button: .right, x: 0, y: 100, clicks: 3)))
        #expect(Map.mouse(.drag, button: .other, at: CGPoint(x: -40, y: 300), in: Self.pane, clicks: 1, flags: [])
            == .mouse(try .init(phase: .drag, button: .other, x: 0, y: 0)), "a drag past the edge pins to it")
    }

    @Test func scrollPhasesAndMomentum() throws {
        func scroll(_ phase: NSEvent.Phase, _ momentum: NSEvent.Phase, dy: CGFloat = -30) -> BrowserHostInput? {
            Map.scroll(at: CGPoint(x: 5, y: 95), in: Self.pane, dx: 0, dy: dy, precise: true, phase: phase, momentum: momentum, flags: [])
        }
        #expect(scroll(.began, []) == .scroll(try .init(x: 5, y: 5, dy: -30, precise: true, phase: .begin)))
        #expect(scroll(.changed, []) == .scroll(try .init(x: 5, y: 5, dy: -30, precise: true, phase: .change)), "sign kept")
        #expect(scroll(.ended, [], dy: 0) == .scroll(try .init(x: 5, y: 5, precise: true, phase: .end)))
        #expect(scroll(.cancelled, [], dy: 0) == .scroll(try .init(x: 5, y: 5, precise: true, phase: .cancel)))
        #expect(scroll([], .began) == .scroll(try .init(x: 5, y: 5, dy: -30, precise: true, momentum: .begin)))
        #expect(scroll([], .changed) == .scroll(try .init(x: 5, y: 5, dy: -30, precise: true, momentum: .change)))
        #expect(scroll([], .ended, dy: 0) == .scroll(try .init(x: 5, y: 5, precise: true, momentum: .end)))
        #expect(scroll(.mayBegin, [], dy: 0) == nil, "fingers down, nothing moved: no host form")
        #expect(scroll(.stationary, [], dy: 0) == nil, "stationary, nothing moved: no zero-delta legacy wheel")
        #expect(scroll([], [], dy: 0) == nil, "an empty wheel event")
        #expect(scroll(.stationary, []) == .scroll(try .init(x: 5, y: 5, dy: -30, precise: true)), "a stationary event that moved still goes")
        #expect(Map.scroll(at: .zero, in: Self.pane, dx: 1, dy: 2, precise: false, phase: [], momentum: [], flags: .option)
            == .scroll(try .init(x: 0, y: 100, dx: 1, dy: 2, mods: 4)), "a wheel mouse: lines, no phases")
        #expect(Map.scroll(at: .zero, in: Self.pane, dx: .nan, dy: 0, precise: true, phase: .changed, momentum: [], flags: []) == nil)
    }

    @Test func magnifyPhasesModsAndPanePoint() throws {
        func magnify(_ phase: NSEvent.Phase, _ amount: CGFloat = 0.25, flags: NSEvent.ModifierFlags = []) -> BrowserHostInput? {
            Map.magnify(at: CGPoint(x: 5, y: 95), in: Self.pane, magnification: amount, phase: phase, flags: flags)
        }
        #expect(magnify(.began) == .magnify(try .init(x: 5, y: 5, magnification: 0.25, phase: .begin)))
        #expect(magnify(.changed, -0.5) == .magnify(try .init(x: 5, y: 5, magnification: -0.5, phase: .change)), "sign kept")
        #expect(magnify(.ended, 0.1) == .magnify(try .init(x: 5, y: 5, magnification: 0.1, phase: .end)))
        #expect(magnify(.cancelled, 0.1) == .magnify(try .init(x: 5, y: 5, magnification: 0.1, phase: .cancel)))
        #expect(magnify(.changed, flags: [.command, .shift]) == .magnify(try .init(x: 5, y: 5, magnification: 0.25, phase: .change, mods: 9)))
        #expect(Map.magnify(at: CGPoint(x: 40, y: 20), in: CGSize(width: 300, height: 80), magnification: 1, phase: .changed, flags: [])
            == .magnify(try .init(x: 40, y: 60, magnification: 1, phase: .change)), "top-left point in a non-origin pane size")
        #expect(magnify(.mayBegin) == nil && magnify(.stationary) == nil && magnify([]) == nil, "no mapped phase")
    }

    @Test func magnifyZeroNonFiniteAndClamp() throws {
        func magnify(_ phase: NSEvent.Phase, _ amount: CGFloat) -> BrowserHostInput? {
            Map.magnify(at: CGPoint(x: 5, y: 95), in: Self.pane, magnification: amount, phase: phase, flags: [])
        }
        #expect(magnify(.changed, 0) == nil, "nothing to apply")
        #expect(magnify(.began, 0) == .magnify(try .init(x: 5, y: 5, magnification: 0, phase: .begin)), "brackets the gesture")
        #expect(magnify(.ended, 0) == .magnify(try .init(x: 5, y: 5, magnification: 0, phase: .end)))
        #expect(magnify(.cancelled, 0) == .magnify(try .init(x: 5, y: 5, magnification: 0, phase: .cancel)))
        let upper = BrowserHostInput.maxMagnification, lower = BrowserHostInput.minMagnification
        #expect(magnify(.changed, 50) == .magnify(try .init(x: 5, y: 5, magnification: upper, phase: .change)))
        #expect(magnify(.changed, -50) == .magnify(try .init(x: 5, y: 5, magnification: lower, phase: .change)), "clamped to -0.99")
        #expect(magnify(.changed, -1) == .magnify(try .init(x: 5, y: 5, magnification: lower, phase: .change)), "-1 = zero factor: clamped")
        #expect(magnify(.changed, -0.99) == .magnify(try .init(x: 5, y: 5, magnification: -0.99, phase: .change)))
        #expect(magnify(.changed, .nan) == nil && magnify(.changed, .infinity) == nil && magnify(.began, -.infinity) == nil)
    }

    @Test func keys() throws {
        let typed = Map.key(down: true, code: 0, chars: "a", charsIgnoring: "a", flags: [], isRepeat: false,
                            calls: [.insert("a", replacement: NSRange(location: NSNotFound, length: 0))])
        #expect(typed?.args() == ["type": "key", "phase": "down", "code": "0", "chars": "a", "charsIgnoring": "a",
                                  "calls": #"[{"op":"insert","r":[-1,0],"s":"a"}]"#])
        #expect(Map.key(down: true, code: 0, chars: "a", charsIgnoring: "a", flags: [], isRepeat: false, calls: [])?.args()["calls"] == nil,
                "no recorded calls: the host lets Chromium handle the key raw")
        #expect(Map.key(down: true, code: 0x35, chars: "\u{1B}", charsIgnoring: "\u{1B}", flags: [], isRepeat: false, calls: nil)
            == .key(try .init(down: true, code: 0x35)), "Escape's control char is dropped, the code carries it")
        #expect(Map.key(down: true, code: 0x7B, chars: "\u{F702}", charsIgnoring: "\u{F702}", flags: .shift, isRepeat: true, calls: nil)
            == .key(try .init(down: true, code: 0x7B, chars: "\u{F702}", charsIgnoring: "\u{F702}", mods: 1, isRepeat: true)))
        #expect(Map.key(down: false, code: 12, chars: "q", charsIgnoring: "q", flags: .command, isRepeat: false, calls: nil)
            == .key(try .init(down: false, code: 12, chars: "q", charsIgnoring: "q", mods: 8)))
        #expect(Map.key(down: true, code: 0x37, chars: "", charsIgnoring: "", flags: .command, isRepeat: false, calls: nil) == nil,
                "a modifier key goes as `modifierKey`, never a keyDown")
        let tooMany = Array(repeating: BrowserTextCall.unmark, count: BrowserHostInput.maxCalls + 1)
        #expect(Map.key(down: true, code: 0, chars: "a", charsIgnoring: "a", flags: [], isRepeat: false, calls: tooMany) == nil)
        let longCall = [BrowserTextCall.insert(String(repeating: "a", count: BrowserHostInput.maxCallTextUTF16 + 1),
                                               replacement: NSRange(location: NSNotFound, length: 0))]
        #expect(Map.key(down: true, code: 0, chars: "a", charsIgnoring: "a", flags: [], isRepeat: false, calls: longCall) == nil,
                "one call's text over 16 Ki UTF-16 units")
    }

    @Test func charactersTooLongFallBackToTheCode() throws {
        let long = String(repeating: "é", count: 9) // 18 B > 16 B
        #expect(Map.key(down: true, code: 0, chars: long, charsIgnoring: "a", flags: .option, isRepeat: false, calls: nil)
            == .key(try .init(down: true, code: 0, mods: 4)), "chars over 16 B dropped (both), code and mods kept")
        let calls: [BrowserTextCall] = [.insert(long, replacement: NSRange(location: NSNotFound, length: 0))]
        let fallback = Map.key(down: true, code: 0, chars: long, charsIgnoring: long, flags: [], isRepeat: false, calls: calls)
        #expect(fallback?.args()["calls"] == BrowserTextCall.json(calls) && fallback?.args()["chars"] == nil, "the recorded text still goes")
    }

    @Test func aKeyUpCarriesItsCalls() throws {
        let calls: [BrowserTextCall] = [.command("insertNewline:")]
        #expect(Map.key(down: false, code: 0x24, chars: "\r", charsIgnoring: "\r", flags: [], isRepeat: false, calls: calls)?.args()
            == ["type": "key", "phase": "up", "code": "36", "chars": "\r", "charsIgnoring": "\r", "calls": #"[{"op":"cmd","sel":"insertNewline:"}]"#])
    }

    @Test func textOutsideAKeyPress() throws {
        #expect(Map.text([]) == nil)
        let long = [BrowserTextCall.insert(String(repeating: "a", count: BrowserHostInput.maxCallTextUTF16 + 1),
                                           replacement: NSRange(location: NSNotFound, length: 0))]
        #expect(Map.text(long) == nil, "one call's text over 16 Ki UTF-16 units")
        #expect(Map.text([.insert("é", replacement: NSRange(location: 2, length: 1))])
            == .text(try .init(calls: #"[{"op":"insert","r":[2,1],"s":"é"}]"#)))
    }
}
