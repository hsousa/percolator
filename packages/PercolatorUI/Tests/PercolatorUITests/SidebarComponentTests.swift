import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

struct ProjectTileStyleTests {
    @Test func aTintedSymbolIsAFilledTintedTileWithAWhiteGlyph() {
        let style = ProjectTileStyle(icon: .symbol("hammer.fill"), tint: "#1C7ED6", selected: false)
        #expect(style.fill == .tint("#1C7ED6"))
        #expect(style.glyph == .symbol("hammer.fill"))
        #expect(style.glyphIsWhite)
        #expect(!style.ring)
    }

    @Test func noTintOrABadTintIsAGrayTile() {
        #expect(ProjectTileStyle(icon: .symbol("hammer.fill"), tint: nil, selected: false).fill == .gray)
        #expect(ProjectTileStyle(icon: .symbol("hammer.fill"), tint: "blue", selected: false).fill == .gray)
        let fallback = ProjectTileStyle(icon: .default, tint: nil, selected: false)
        #expect(fallback.fill == .gray)
        #expect(fallback.glyph == .symbol(ProjectTileStyle.defaultSymbol))
    }

    /// The shown tint (#248): a repo layer's colour (even the crimson preset), else a global one, never the daemon's
    /// built-in default (that is Default).
    @Test func theShownTintSkipsOnlyTheInheritedBuiltInDefault() {
        func settings(_ entry: ProjectSettingEntry) -> ProjectSettings { ProjectSettings(entries: [.tint: entry]) }
        #expect(ProjectTint.shown(nil) == nil)
        #expect(ProjectTint.shown(ProjectSettings()) == nil)
        #expect(ProjectTint.shown(settings(ProjectSettingEntry(inherited: .string(TintHex.builtInDefault)))) == nil)
        #expect(ProjectTint.shown(settings(ProjectSettingEntry(inherited: .string("#2F9E44")))) == "#2F9E44")
        let crimson = settings(ProjectSettingEntry(user: .string("#B3122E"), inherited: .string(TintHex.builtInDefault)))
        #expect(ProjectTint.shown(crimson) == "#B3122E")
        #expect(ProjectTint.shown(settings(ProjectSettingEntry(shared: .string("#1C7ED6"), inherited: .string("#2F9E44")))) == "#1C7ED6")
    }

    @Test func aDefaultIconStillTakesTheProjectsTint() {
        #expect(ProjectTileStyle(icon: .default, tint: "#2F9E44", selected: false).fill == .tint("#2F9E44"))
    }

    @Test func selectionTurnsASymbolTileTranslucentWhite() {
        for icon in [ProjectIcon.symbol("hammer.fill"), .default] {
            for tint in [nil, "#2F9E44"] {
                let selected = ProjectTileStyle(icon: icon, tint: tint, selected: true)
                #expect(selected.fill == .translucentWhite, "\(icon) \(String(describing: tint))")
                #expect(selected.glyphIsWhite)
                #expect(!selected.ring)
                #expect(selected != ProjectTileStyle(icon: icon, tint: tint, selected: false))
            }
        }
    }

    /// An image (#133) keeps its own colours; selection rings it in white instead of washing it out.
    @Test func anImageKeepsItsColoursAndIsRingedWhenSelected() {
        let plain = ProjectTileStyle(icon: .image("logo"), tint: "#2F9E44", selected: false, hasImage: true)
        let selected = ProjectTileStyle(icon: .image("logo"), tint: "#2F9E44", selected: true, hasImage: true)
        #expect(plain.fill == .image && selected.fill == .image)
        #expect(plain.glyph == .image("logo"))
        #expect(!plain.ring && selected.ring)
        #expect(!plain.glyphIsWhite)
    }

    /// No decoded image (still loading, removed, failed, undecodable): the default tile, so a bad image never leaves
    /// a blank or odd tile.
    @Test func anImageWithoutDataIsTheDefaultTile() {
        for selected in [false, true] {
            let style = ProjectTileStyle(icon: .image("logo"), tint: "#2F9E44", selected: selected, hasImage: false)
            #expect(style == ProjectTileStyle(icon: .default, tint: "#2F9E44", selected: selected))
        }
    }

    @Test func aResolvedIconMapsToTheTilesIcon() {
        #expect(ProjectIcon(resolved: nil) == .default)
        #expect(ProjectIcon(resolved: .symbol("hammer.fill")) == .symbol("hammer.fill"))
        #expect(ProjectIcon(resolved: .image(path: "assets/logo.png", token: "abc")) == .image("abc"))
    }

    @Test func theSidebarTilesAccessibilityValueNamesTheShownIcon() {
        #expect(ProjectIcon.symbol("star.fill").accessibilityValue == "symbol:star.fill")
        #expect(ProjectIcon.image("abc").accessibilityValue == "image")
        #expect(ProjectIcon.default.accessibilityValue == "default")
    }
}

struct ApprovalButtonsTests {
    @Test func allowAndDenyKeepTheTranscriptsIdsAndDecisions() {
        #expect(ApprovalChoice.allCases == [.allow, .deny])
        #expect(ApprovalChoice.allow.accessibilityID == "approval-allow")
        #expect(ApprovalChoice.deny.accessibilityID == "approval-deny")
        #expect(ApprovalChoice.allow.decision == .allow)
        #expect(ApprovalChoice.deny.decision == .deny(message: nil))
    }

    @MainActor @Test func choosingSendsTheDecision() {
        var sent: [PermissionDecision] = []
        let buttons = ApprovalButtons(summary: PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash")) {
            sent.append($0)
        }
        buttons.choose(.deny)
        buttons.choose(.allow)
        #expect(sent == [.deny(message: nil), .allow])
    }

    @Test func moreThanOnePendingShowsTheOthersCount() {
        #expect(ApprovalButtons.moreText(PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash", count: 1)) == nil)
        #expect(ApprovalButtons.moreText(PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash", count: 3)) == "+2")
        #expect(ApprovalButtons.moreText(PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash", count: 0)) == nil)
    }
}

struct ProviderMarkMonochromeTests {
    @Test func monochromeForcesTheTemplateWhite() {
        let icon = ProviderIcon(assetName: "claude", symbol: "c.square.fill")
        #expect(ProviderMark.rendering(for: icon, monochrome: false) == .init(drawing: .asset("claude"), forcesWhite: false))
        #expect(ProviderMark.rendering(for: icon, monochrome: true) == .init(drawing: .asset("claude"), forcesWhite: true))
        let letter = ProviderIcon(assetName: nil, symbol: "z.square.fill")
        #expect(ProviderMark.rendering(for: letter, monochrome: true) == .init(drawing: .symbol("z.square.fill"), forcesWhite: true))
    }

    #if os(macOS)
    /// Drawn on black, the monochrome mark is white whatever foreground the row gives it; the plain one takes it.
    @MainActor @Test func monochromeDrawsDifferently() throws {
        let icon = ProviderIcon(assetName: "claude", symbol: "c.square.fill")
        func pixels(_ monochrome: Bool, _ color: Color = .black) throws -> Data {
            let view = ProviderMark(icon: icon, monochrome: monochrome).foregroundStyle(color).background(.black)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let data = try #require(image.dataProvider?.data as Data?)
            return data
        }
        let plain = try pixels(false)
        let mono = try pixels(true)
        #expect(plain != mono)
        // The plain mark takes the row's foreground; the monochrome one ignores it.
        #expect(try pixels(false, .red) != pixels(false, .blue))
        #expect(try pixels(true, .red) == pixels(true, .blue))
    }
    #endif
}
