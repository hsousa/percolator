import Foundation
import Testing
#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
#endif
@testable import PercolatorUI

/// `TerminalTheme`, `TerminalColor` and `TerminalScreenState`: the engine-neutral values a renderer takes and shows.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalThemeValueTests {
    @Test func xcolorIsSixteenBitsPerChannel() {
        #expect(TerminalColor(red: 0xFFFF, green: 0x0102, blue: 0).xcolor == "rgb:ffff/0102/0000")
    }

    @Test func unitComponentsRoundClampAndTreatNaNAsZero() {
        #expect(TerminalColor(unitRed: 1.0, green: 0.5, blue: 0.0) == TerminalColor(red: 0xFFFF, green: 0x8000, blue: 0))
        #expect(TerminalColor(unitRed: 2.0, green: -1.0, blue: .nan) == TerminalColor(red: 0xFFFF, green: 0, blue: 0))
    }

    /// The system's text colours per scheme: dark text on a light background, light on dark (the look before themes).
    @Test func systemThemesAreTheSystemTextColoursPerScheme() {
        let light = TerminalTheme.system(.light)
        let dark = TerminalTheme.system(.dark)
        #expect(light.scheme == .light)
        #expect(dark.scheme == .dark)
        #expect(light.background.red > 0xF000 && light.foreground.red < 0x4000)
        #expect(dark.background.red < 0x4000 && dark.foreground.red > 0xC000)
    }

    /// Increase Contrast has its own colours per scheme, resolved once (the same value every time SwiftUI asks).
    @Test func increasedContrastThemesKeepTheirSchemeAndAreStable() {
        for scheme in [TerminalTheme.Scheme.light, .dark] {
            let high = TerminalTheme.system(scheme, increasedContrast: true)
            #expect(high.scheme == scheme)
            #expect(high == TerminalTheme.system(scheme, increasedContrast: true))
        }
        #expect(TerminalTheme.system(.dark, increasedContrast: true).background.red < 0x4000)
        #expect(TerminalTheme.system(.light, increasedContrast: true).background.red > 0xC000)
    }

    @Test func screenLinesTrimTrailingBlanksAndSkipContinuationCells() {
        typealias Cell = TerminalScreenState.Cell
        let screen = TerminalScreenState(
            cols: 4, rows: 2,
            cells: [
                [Cell(text: "界", width: 2), Cell(text: "", width: 0), Cell(text: "a"), Cell(text: "")],
                [Cell(text: ""), Cell(text: "b"), Cell(text: " "), Cell(text: "")],
            ],
            cursor: .init(col: 0, row: 0), modes: .init()
        )
        #expect(screen.lines == ["界a", " b"])
        #expect(screen.cell(col: 2, row: 0)?.text == "a")
        #expect(screen.cell(col: 4, row: 0) == nil)
        #expect(screen.cell(col: 0, row: 2) == nil)
        #expect(TerminalScreenState.empty.lines.isEmpty)
    }
}

#if os(macOS)
/// The SwiftTerm renderer's theme and selection, beyond what the conformance fixtures check.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SwiftTermRendererThemeTests {
    private func renderer() -> SwiftTermRenderer {
        SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
    }

    /// A native colour as SwiftTerm stores it in its parser (`UInt16(component * 65535)`, truncating).
    private func components(_ color: NSColor) -> TerminalColor? {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        func channel(_ value: CGFloat) -> UInt16 { UInt16(min(max(value, 0), 1) * 65_535) }
        return TerminalColor(red: channel(srgb.redComponent), green: channel(srgb.greenComponent), blue: channel(srgb.blueComponent))
    }

    /// What it draws is what it reports: the view's default colours are the theme's.
    @Test func theDefaultColoursAreTheThemes() {
        let view = renderer()
        view.apply(theme: .system(.dark))
        #expect(components(view.nativeBackgroundColor) == TerminalTheme.system(.dark).background)
        #expect(components(view.nativeForegroundColor) == TerminalTheme.system(.dark).foreground)
        #expect(view.appliedTheme == .system(.dark))
    }

    /// SwiftUI updates the host on every pass: the same theme again assigns nothing (a colour assignment re-renders).
    @Test func anUnchangedThemeIsNotReassigned() {
        let view = renderer()
        let before = view.themeAssignments
        view.apply(theme: .system(.dark))
        view.apply(theme: .system(.dark))
        #expect(view.themeAssignments == before + 1)
        view.apply(theme: .system(.light))
        #expect(view.themeAssignments == before + 2)
    }

    /// A program not subscribed to colour-scheme updates gets no unsolicited report on a switch.
    @Test func aSwitchSendsNothingToAProgramThatDidNotSubscribe() async {
        let view = renderer()
        var input = ""
        view.onInput = { input += String(decoding: $0, as: UTF8.self) }
        await view.drained()
        view.apply(theme: .system(.dark))
        view.apply(theme: .system(.light))
        #expect(await staysFalse(for: .milliseconds(100)) { !input.isEmpty })
    }

    /// Scrolled back, the screen is still the program's (live) one, in the cursor's frame: never the viewport's history.
    @Test func theScreenIsTheLiveOneWhileScrolledBack() async {
        let driver = MacSwiftTermDriver()
        let view = driver.make(cols: 40, rows: 10)
        view.feed(Data((1...30).map { "line \($0)" }.joined(separator: "\r\n").utf8))
        await view.drained()
        let live = view.screen()
        #expect(live.lines.first == "line 21")
        #expect(live.lines.last == "line 30")
        #expect(live.cursor == .init(col: 7, row: 9))
        view.scrollUp(lines: 5)
        // The viewport moved (accessibility reads what is visible).
        #expect((view.accessibilityValue() as? String)?.hasPrefix("line 16") == true)
        #expect(view.screen() == live)
    }

    @Test func selectionReadsAndClears() async {
        let view = renderer()
        view.feed(Data("hello".utf8))
        await view.drained()
        #expect(view.selectedText == nil)
        view.selectAll(nil)
        #expect(view.selectedText?.contains("hello") == true)
        view.clearSelection()
        #expect(view.selectedText == nil)
    }
}

/// `TerminalSurfaceView` hands the window's colour scheme to the renderer: on creation, on a renderer shown again
/// (unparked), and when the appearance changes.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalSurfaceThemeWiringTests {
    @Observable @MainActor final class Visibility {
        var shown = true
    }

    struct Harness: View {
        let session: TerminalSession
        let visibility: Visibility
        var body: some View {
            if visibility.shown { TerminalSurfaceView(session: session) }
        }
    }

    private func renderer(in view: NSView) -> SwiftTermRenderer? {
        (view as? SwiftTermRenderer) ?? view.subviews.lazy.compactMap { renderer(in: $0) }.first
    }

    @Test func theSurfaceFollowsTheWindowsAppearance() async throws {
        let session = TerminalSession(terminal: TerminalID(host: HostID(rawValue: "h"), local: "t"), source: { nil })
        session.start()
        let visibility = Visibility()
        let host = NSHostingView(rootView: Harness(session: session, visibility: visibility).frame(width: 400, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let view = try #require(renderer(in: host))
        #expect(view.appliedTheme?.scheme == .dark)

        window.appearance = NSAppearance(named: .aqua)
        #expect(await waitFor {
            host.layoutSubtreeIfNeeded()
            return view.appliedTheme?.scheme == .light
        })

        // Hidden (parked), the appearance changes, shown again: the same renderer takes the window's scheme.
        visibility.shown = false
        #expect(await waitFor {
            host.layoutSubtreeIfNeeded()
            return renderer(in: host) == nil
        })
        window.appearance = NSAppearance(named: .darkAqua)
        visibility.shown = true
        #expect(await waitFor {
            host.layoutSubtreeIfNeeded()
            return renderer(in: host) === view && view.appliedTheme?.scheme == .dark
        })
        await session.stop()
    }
}
#endif
