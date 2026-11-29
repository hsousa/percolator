import Foundation
import PercolatorProtocol
@testable import PercolatorUI
import SwiftUI
import Testing

@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteGeometryTests {
    @Test func theMacGeometryKeepsTheMacPalettesLook() {
        let mac = PaletteGeometry.mac
        #expect(mac.rowMinHeight == 0, "Mac rows size to their text")
        #expect(mac.rowHorizontalPadding == Spacing.l)
        #expect(mac.rowVerticalPadding == Spacing.s)
        #expect(mac.symbolWidth == 18)
        #expect(mac.selectionCornerRadius == 6)
        #expect(mac.listPadding == Spacing.xs)
        #expect(mac.formPadding == Spacing.xl)
        #expect(!mac.groupsSections)
        #expect(mac.choiceStyle == .buttons, "each option keeps its own id")
        #expect(!mac.showsPushChevron)
        #expect(!mac.rowActionsMenu, "the Mac lists actions with ⌘K")
    }

    @Test func theTouchGeometryHasFullSizeTargetsInGroupedSections() {
        let touch = PaletteGeometry.touch
        #expect(touch.rowMinHeight >= 44, "a touch target")
        #expect(touch.groupsSections)
        #expect(touch.sectionCornerRadius > 0)
        #expect(touch.choiceStyle == .segmented)
        #expect(touch.showsPushChevron)
        #expect(touch.symbolWidth > PaletteGeometry.mac.symbolWidth)
        #expect(touch.rowActionsMenu, "long-press lists every action (#1082)")
        #expect(touch.chipMinSize >= 44, "scope and host chips are full touch targets")
    }

    @Test func theEnvironmentDefaultsToTheMac() {
        #expect(EnvironmentValues().paletteGeometry == .mac)
    }

    @Test func onlyARowWhoseFirstActionOpensSomethingShowsAChevronAndOnlyOnTouch() {
        let page = PalettePage(id: "page", title: "Page", content: .list([]))
        let pushing = [
            PaletteEffect.push(page), .pushPage { nil }, .enterScope("files"),
        ]
        for effect in pushing {
            let item = Self.item(effect)
            #expect(PaletteGeometry.touch.showsChevron(for: item))
            #expect(!PaletteGeometry.mac.showsChevron(for: item))
        }
        for effect in [PaletteEffect.run {}, .apply {}, .setHostScope(.all)] {
            #expect(!PaletteGeometry.touch.showsChevron(for: Self.item(effect)))
        }
        let none = PaletteItem(id: "none", title: "None", section: "s", actions: [])
        #expect(!PaletteGeometry.touch.showsChevron(for: none))
    }

    @Test func aTitleEmphasisesTheMatchedCharacters() {
        let text = PaletteRowText.emphasised("Open", offsets: [0, 2])
        let bold = text.runs.filter { $0.font != nil }.map { String(text[$0.range].characters) }
        #expect(bold == ["O", "e"])
        #expect(String(text.characters) == "Open")
    }

    @Test func aSnippetEmphasisesItsMatches() {
        let snippet = PaletteSnippet(text: "find the bug", matches: [HistorySearchMatch(start: 9, length: 3)])
        let text = PaletteRowText.emphasised(snippet)
        let marked = text.runs.filter { $0.backgroundColor != nil }.map { String(text[$0.range].characters) }
        #expect(marked == ["bug"])
        #expect(String(text.characters) == "find the bug")
    }

    @Test func aShortcutSplitsIntoOneCapPerModifierAndOneForTheRest() {
        #expect(PaletteKeycaps.caps("⇧⌘N") == ["⇧", "⌘", "N"])
        #expect(PaletteKeycaps.caps("⌘↵") == ["⌘", "↵"])
        #expect(PaletteKeycaps.caps("↵") == ["↵"])
        #expect(PaletteKeycaps.caps("⌥F12") == ["⌥", "F12"])
        #expect(PaletteKeycaps.caps("") == [])
    }

    private static func item(_ effect: PaletteEffect) -> PaletteItem {
        PaletteItem(id: "row", title: "Row", section: "s", actions: [PaletteAction(id: "a", title: "A", effect: effect)])
    }
}
