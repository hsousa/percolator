import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

/// #355: a tab's width is capped (`TabItem.maxWidth`) whatever its title; a long title truncates instead of widening
/// the tab, a short one keeps its natural width.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TabItemWidthTests {
    static let host = HostID(rawValue: "h")
    static let browser = BrowserTabID(host: host, local: "b")
    static let preview = PreviewTabID(host: host, local: "p")
    static let longTitle = String(repeating: "A very long page title that keeps going ", count: 8)

    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
        status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
        browserTabs: [BrowserTab(id: browser, url: "https://example.com/", title: longTitle)],
        previewTabs: [PreviewTab(id: preview, path: "/tmp/\(longTitle.replacingOccurrences(of: " ", with: "-")).md")]
    )

    private func width(of surface: Surface, closeable: Bool = true, in session: Session = Self.session) -> CGFloat {
        let item = TabItem(
            surface: surface, presentation: TabPresentation(surface: surface, session: session),
            isSelected: false, isRegionFocused: true, isCloseable: closeable, moveTargets: [], select: {}, close: {}, move: { _ in }
        )
        // Like the tab bar: a horizontal ScrollView proposes no width, so the tab takes its ideal width.
        let view = NSHostingView(rootView: item.fixedSize())
        return view.fittingSize.width
    }

    @Test func aBrowserTabWithAVeryLongTitleStaysWithinTheCap() {
        let width = width(of: .browser(Self.browser))
        #expect(width <= TabItem.maxWidth + 0.5)
        // A truncated title ends on a whole glyph plus ellipsis, so it may stop a few points short of the cap.
        #expect(width > TabItem.maxWidth - 8, "a long title fills the cap: \(width)")
    }

    @Test func aLongPreviewFileNameIsCappedToo() {
        #expect(width(of: .preview(Self.preview)) <= TabItem.maxWidth + 0.5)
    }

    @Test func aShortTitleKeepsItsNaturalWidth() {
        #expect(width(of: .files) < TabItem.maxWidth - 40)
    }

    @Test func aCloseableTabIsAsWideAsAnyOther() {
        #expect(width(of: .files, closeable: true) == width(of: .files, closeable: false))
    }

    /// #1393: the program icon takes the terminal glyph's room.
    @Test func aRunningProgramNeverResizesItsTab() {
        let id = TerminalID(host: Self.host, local: "t")
        let widths = [nil, ["nvim"], ["make"], ["claude"]].map { (program: [String]?) in
            var session = Self.session
            session.terminals = [TerminalInfo(
                id: id, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0), program: program)]
            return width(of: .terminal(id), in: session)
        }
        #expect(Set(widths).count == 1, "\(widths)")
    }

    /// The toolbar title: a fractional width would shift its tile half a point from session to session.
    @Test(arguments: [(117.0, 117.0), (156.5, 157.0), (500.0, 420.0)])
    func aWholePointWidthIsRoundedUpWithinTheCap(ideal: CGFloat, expected: CGFloat) {
        let view = NSHostingView(rootView: CappedWidth(limit: 420, wholePoints: true) {
            Color.clear.frame(minWidth: 0, idealWidth: ideal, maxWidth: ideal).frame(height: 10)
        }.fixedSize())
        #expect(view.fittingSize.width == expected)
    }
}
