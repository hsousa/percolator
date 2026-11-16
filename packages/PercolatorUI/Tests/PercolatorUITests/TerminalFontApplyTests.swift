#if os(macOS)
import AppKit
import Observation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// `SwiftTermRenderer.apply(fontFamily:size:)`: setting SwiftTerm's `font` resets glyph caches and clears the
/// selection, so it is only assigned when the resolved font changes.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalFontApplyTests {
    private let systemMono13 = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    private func renderer() -> SwiftTermRenderer {
        SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
    }

    @Test func startsWithSystemMono13AndTheNerdFontFallback() {
        let view = renderer()
        #expect(view.font.fontName == systemMono13.fontName)
        #expect(view.font.pointSize == 13)
        #expect(view.glyphFallbackProvider === NerdFontGlyphFallback.shared)
        #expect(view.fontAssignments == 0)
    }

    @Test func aKnownFamilyOrPostScriptNameApplies() {
        let view = renderer()
        view.apply(fontFamily: "Menlo", size: 15)
        #expect(view.font.familyName == "Menlo")
        #expect(view.font.pointSize == 15)
        view.apply(fontFamily: "Courier-Bold", size: 15)
        #expect(view.font.fontName == "Courier-Bold")
        #expect(view.fontAssignments == 2)
    }

    @Test func unknownEmptyOrNilFamilyFallsBackToSystemMono() {
        let view = renderer()
        view.apply(fontFamily: "No Such Font Family 125", size: 14)
        #expect(view.font.fontName == systemMono13.fontName)
        #expect(view.font.pointSize == 14)
        for family in [nil, "", "   "] as [String?] {
            view.apply(fontFamily: "Menlo", size: 14)
            view.apply(fontFamily: family, size: 14)
            #expect(view.font.fontName == systemMono13.fontName)
        }
    }

    @Test func unchangedInputsDoNotReassignTheFont() {
        let view = renderer()
        view.apply(fontFamily: nil, size: 13)
        #expect(view.fontAssignments == 0) // same as configure()'s font
        view.apply(fontFamily: "Menlo", size: 12)
        view.apply(fontFamily: "Menlo", size: 12)
        view.apply(fontFamily: " Menlo ", size: 12)
        #expect(view.fontAssignments == 1)
        view.apply(fontFamily: "Menlo", size: 13)
        #expect(view.fontAssignments == 2)
    }

    @Test func unchangedNormalizedInputSkipsResolutionAndChangedInputResolvesAgain() {
        let view = renderer()
        view.apply(fontFamily: "Menlo", size: 12)
        #expect(view.fontResolutions == 1)
        view.apply(fontFamily: "Menlo", size: 12)
        view.apply(fontFamily: " Menlo ", size: 12) // normalizes to the same input
        view.apply(fontFamily: "Menlo", size: 12.0)
        #expect(view.fontResolutions == 1)
        view.apply(fontFamily: "Menlo", size: 14)
        #expect(view.fontResolutions == 2)
        view.apply(fontFamily: "Courier", size: 14)
        #expect(view.fontResolutions == 3)
        view.apply(fontFamily: "Menlo", size: 100) // clamps to 24, a new input
        view.apply(fontFamily: "Menlo", size: 24) // same after clamping
        #expect(view.fontResolutions == 4)
        #expect(view.font.pointSize == 24)
    }

    private func screen(_ view: SwiftTermRenderer) -> [String] {
        (view.accessibilityValue() as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// A live font change must not soft-reset (DECSTR) what runs in the terminal: application cursor keys (DECCKM, set
    /// by vim/htop/tmux) survive, so ↑ still sends `ESC O A`. (IRM can't probe it: SwiftTerm's soft reset leaves the
    /// buffers' insert flag set.)
    @Test func aLiveFontChangeKeepsTerminalModes() async {
        let view = renderer()
        var input: [String] = []
        view.onInput = { input.append(String(decoding: $0, as: UTF8.self)) }
        view.feed(Data("vim\u{1B}[?1h".utf8))
        await view.drained()
        #expect(screen(view).first == "vim") // parsed before the font changes
        view.sendKeyUp()
        view.apply(fontFamily: nil, size: 20)
        #expect(view.fontAssignments == 1)
        view.sendKeyUp()
        #expect(input == ["\u{1B}OA", "\u{1B}OA"])
    }

    /// The new cell size still re-grids the terminal and reports the new size to the session.
    @Test func aLiveFontChangeResizesTheGridAndReportsIt() {
        let view = renderer()
        var sizes: [String] = []
        view.onResize = { sizes.append("\($0)x\($1)") }
        let before = view.terminalDimensions
        view.apply(fontFamily: nil, size: 24)
        let after = view.terminalDimensions
        #expect(after.cols < before.cols)
        #expect(after.rows < before.rows)
        #expect(sizes.last == "\(after.cols)x\(after.rows)")
        #expect(view.frame.size == CGSize(width: 640, height: 400))
    }

    @Test func outOfRangeOrNaNSizesClampOrDefault() {
        let view = renderer()
        view.apply(fontFamily: nil, size: 2)
        #expect(view.font.pointSize == 9)
        view.apply(fontFamily: nil, size: 400)
        #expect(view.font.pointSize == 24)
        view.apply(fontFamily: nil, size: .nan)
        #expect(view.font.pointSize == 13)
    }
}

/// `TerminalSurfaceView` hands its font settings to the renderer, on creation and on every update.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalSurfaceFontWiringTests {
    @Observable @MainActor final class Settings {
        var family: String?
        var size: Double
        init(family: String?, size: Double) { self.family = family; self.size = size }
    }

    struct Harness: View {
        let session: TerminalSession
        let settings: Settings
        var body: some View {
            TerminalSurfaceView(session: session, fontFamily: settings.family, fontSize: settings.size)
        }
    }

    private func renderer(in view: NSView) -> SwiftTermRenderer? {
        (view as? SwiftTermRenderer) ?? view.subviews.lazy.compactMap { renderer(in: $0) }.first
    }

    @Test func surfaceAppliesTheFontOnCreationAndOnEveryUpdate() async throws {
        let session = TerminalSession(terminal: TerminalID(host: HostID(rawValue: "h"), local: "t"), source: { nil })
        let settings = Settings(family: "Menlo", size: 15)
        let host = NSHostingView(rootView: Harness(session: session, settings: settings).frame(width: 400, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let view = try #require(renderer(in: host))
        #expect(view.font.familyName == "Menlo")
        #expect(view.font.pointSize == 15)

        settings.size = 18
        settings.family = "Courier"
        #expect(await waitUntil {
            host.layoutSubtreeIfNeeded()
            return view.font.familyName == "Courier" && view.font.pointSize == 18
        })
        #expect(view.font.familyName == "Courier")
        #expect(view.font.pointSize == 18)
    }
}
#endif
