import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

/// A bar's tabs share its width (`TabWidth`), and a tab is that wide whatever its title: a long one truncates.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TabItemWidthTests {
    static let host = HostID(rawValue: "h")
    static let browser = BrowserTabID(host: host, local: "b")
    static let preview = PreviewTabID(host: host, local: "p")
    static let width: CGFloat = 140
    static let longTitle = String(repeating: "A very long page title that keeps going ", count: 8)

    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
        status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
        browserTabs: [BrowserTab(id: browser, url: "https://example.com/", title: longTitle)],
        previewTabs: [PreviewTab(id: preview, path: "/tmp/\(longTitle.replacingOccurrences(of: " ", with: "-")).md")]
    )

    private func width(of surface: Surface, in session: Session = Self.session) -> CGFloat {
        let item = TabItem(
            surface: surface, presentation: TabPresentation(surface: surface, session: session),
            width: Self.width, isSelected: false, isAlone: false, isRegionFocused: true, moveTargets: [],
            select: {}, close: {}, clickClose: {}, move: { _ in }
        )
        // Like the tab bar: a horizontal ScrollView proposes no width.
        let view = NSHostingView(rootView: item.fixedSize())
        return view.fittingSize.width
    }

    @Test func aTabIsAsWideAsItsShareWhateverItsTitle() {
        #expect(width(of: .browser(Self.browser)) == Self.width)
        #expect(width(of: .preview(Self.preview)) == Self.width)
        #expect(width(of: .files) == Self.width)
    }

    @Test func tabsShareTheBarDownToTheMinimum() {
        #expect(TabWidth.width(bar: 604, count: 1) == 600)
        #expect(TabWidth.width(bar: 604, count: 4) == 150)
        #expect(TabWidth.width(bar: 604, count: 7) == TabWidth.minimum)
        #expect(TabWidth.width(bar: 0, count: 0) == TabWidth.minimum)
    }

    @Test func aHeldWidthStopsTabsGrowingButNotShrinking() {
        #expect(TabWidth.width(bar: 604, count: 3, held: 150) == 150, "a tab closed")
        #expect(TabWidth.width(bar: 604, count: 5, held: 150) == 120, "a tab opened meanwhile")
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
