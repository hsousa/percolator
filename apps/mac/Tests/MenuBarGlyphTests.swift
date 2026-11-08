import AppKit
import Testing
@testable import Percolator_Dev

@MainActor
@Suite(.timeLimit(.minutes(1))) struct MenuBarGlyphTests {
    @Test func namesFollowBuildAndWaitingState() {
        #expect(MenuBarGlyph.assetName(waiting: false, isDev: false) == "MenuBarGlyphProd")
        #expect(MenuBarGlyph.assetName(waiting: true, isDev: false) == "MenuBarGlyphProdBadge")
        #expect(MenuBarGlyph.assetName(waiting: false, isDev: true) == "MenuBarGlyphDev")
        #expect(MenuBarGlyph.assetName(waiting: true, isDev: true) == "MenuBarGlyphDevBadge")
    }

    @Test func everyNamedImageSetResolvesAsATemplate() throws {
        #expect(Set(MenuBarGlyph.allNames).count == 4)
        for name in MenuBarGlyph.allNames {
            let image = try #require(NSImage(named: name), "missing image set \(name)")
            #expect(image.isTemplate, "\(name) must be a template image")
        }
    }

    @Test func thisBuildPicksTheDevGlyphOnlyInDebug() {
        #if DEBUG
        #expect(MenuBarGlyph.isDevBuild)
        #else
        #expect(!MenuBarGlyph.isDevBuild)
        #endif
    }
}
