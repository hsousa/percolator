#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The Mac's drawn session row (#1715): it reads as the SwiftUI row does, to the eye and to accessibility.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SidebarSessionRowNSViewTests {
    private func spec(_ content: SidebarRowContent, canRespond: Bool = false) -> SidebarSessionRowSpec {
        SidebarSessionRowSpec(
            content: content, title: content.name, provider: nil, leadingInset: SidebarMetrics.sessionTextInset(projectLeading: 0),
            tree: SidebarTreePosition(projectLeading: 0, isLast: false), canRespond: canRespond)
    }

    private func row(_ spec: SidebarSessionRowSpec, width: CGFloat = 248) -> SidebarSessionRowNSView {
        let view = SidebarSessionRowNSView(frame: CGRect(x: 0, y: 0, width: width, height: SidebarSessionRowNSView.height(of: spec, width: width)))
        view.spec = spec
        view.layoutSubtreeIfNeeded()
        return view
    }

    private func elements(_ view: SidebarSessionRowNSView) -> [NSAccessibilityElement] {
        (view.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
    }

    /// A title is as wide drawn as SwiftUI's `Text` in the same weight: the two rows truncate at the same place.
    @Test(arguments: [SidebarModel.GlyphState.idle, .unread])
    func theTitleIsAsWideAsSwiftUIs(glyph: SidebarModel.GlyphState) {
        let content = SidebarRowContent(name: "Session 2 of project 0 with a fairly long name", glyph: glyph)
        let weight = SidebarRowStyle(content: content).titleWeight
        let swiftUI = NSHostingView(rootView: Text(verbatim: content.name).fontWeight(weight).lineLimit(1).fixedSize()).fittingSize.width
        let drawn = (content.name as NSString).size(withAttributes: [.font: SidebarSessionRowNSView.titleFont(content)]).width
        #expect(abs(drawn - swiftUI) < 1, "drawn \(drawn), SwiftUI \(swiftUI)")
    }

    /// The trunk is as dark as the SwiftUI stub above it, in the header: the label colour's own alpha times the factor.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theTrunkIsAsDarkAsTheHeadersStub(_ name: NSAppearance.Name) throws {
        let view = row(spec(SidebarRowContent(name: "main", glyph: .idle)))
        view.appearance = NSAppearance(named: name)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / view.bounds.width
        // Summed across the line, so its place between pixels doesn't matter.
        let trunk = SidebarMetrics.trunkX(projectLeading: 0)
        let columns = Int((trunk - 2) * scale)..<Int((trunk + 2) * scale)
        let ink = columns.reduce(0.0) { $0 + Double(rep.colorAt(x: $1, y: Int(3 * scale))?.alphaComponent ?? 0) } / scale
        let base = try TranscriptDrawnColourTests.resolved(.secondaryLabelColor, in: name).alpha
        #expect(abs(ink - base * SidebarMetrics.treeLineOpacity) < 0.02, "drawn \(ink), label alpha \(base)")
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theInactiveSelectionScalesTheLabelColoursAlpha(_ name: NSAppearance.Name) throws {
        let drawn = try TranscriptDrawnColourTests.resolved(SidebarDrawnColours.inactiveSelection, in: name).alpha
        let base = try TranscriptDrawnColourTests.resolved(.secondaryLabelColor, in: name).alpha
        #expect(abs(drawn - base * SidebarMetrics.inactiveSelectionOpacity) < 0.002)
    }

    @Test func aPlainRowIsOneLeafWithTheRowsIDAndLabel() {
        let view = row(spec(SidebarRowContent(name: "main", glyph: .working)))
        let elements = elements(view)
        #expect(elements.count == 1)
        #expect(elements.first?.accessibilityIdentifier() == "session-row-main")
        #expect(elements.first?.accessibilityRole() == .group)
        #expect(elements.first?.accessibilityLabel() == SidebarRowText.accessibilityLabel(SidebarRowContent(name: "main", glyph: .working), provider: nil, now: Date()))
        #expect(view.frame.height == SidebarMetrics.sessionRowHeight)
    }

    /// A parent's chevron is a button beside the leaf; pressing it toggles the children.
    @Test func aParentsChevronIsAButtonThatToggles() throws {
        let content = SidebarRowContent(name: "main", glyph: .idle, childrenRollup: SidebarModel.Rollup(count: 2, needYou: 0, worst: nil))
        let view = row(spec(content))
        var toggled = 0
        view.onToggleChildren = { toggled += 1 }
        let toggle = try #require(elements(view).first { $0.accessibilityIdentifier() == "session-children-toggle-main" })
        #expect(toggle.accessibilityRole() == .button)
        #expect(toggle.accessibilityLabel() == "Collapse children")
        #expect(toggle.accessibilityPerformPress())
        #expect(toggled == 1)
    }
}
#endif
