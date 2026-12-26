import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ProjectTileStyleTests {
    @Test func aTintedSymbolIsAFilledTintedTileWithAWhiteGlyph() {
        let style = ProjectTileStyle(icon: .symbol("hammer.fill"), tint: "#1C7ED6")
        #expect(style.fill == .tint("#1C7ED6"))
        #expect(style.glyph == .symbol("hammer.fill"))
        #expect(style.glyphIsWhite)
    }

    @Test func noTintOrABadTintIsAGrayTile() {
        #expect(ProjectTileStyle(icon: .symbol("hammer.fill"), tint: nil).fill == .gray)
        #expect(ProjectTileStyle(icon: .symbol("hammer.fill"), tint: "blue").fill == .gray)
        let fallback = ProjectTileStyle(icon: .default, tint: nil)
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

    /// #1583
    @Test func anEmojiKeepsItsColoursOnAWashOfTheTint() {
        let tinted = ProjectTileStyle(icon: .emoji("🚀"), tint: "#7048E8")
        #expect(tinted.fill == .wash("#7048E8"))
        #expect(tinted.glyph == .emoji("🚀"))
        #expect(!tinted.glyphIsWhite)
        #expect(ProjectTileStyle(icon: .emoji("🚀"), tint: nil).fill == .wash(nil))
        #expect(ProjectIcon(resolved: .emoji("🚀")) == .emoji("🚀"))
        #expect(ProjectIcon(resolved: .emoji("rocket")) == .default)
        #expect(ProjectIcon.emoji("🚀").accessibilityValue == "emoji:🚀")
    }

    @Test func colourNames() {
        #expect(ProjectTint.name(of: nil) == "Default")
        #expect(ProjectTint.name(of: "#7048e8") == "Violet")
        #expect(ProjectTint.name(of: "#123456") == "Custom color")
    }

    @Test func aDefaultIconStillTakesTheProjectsTint() {
        #expect(ProjectTileStyle(icon: .default, tint: "#2F9E44").fill == .tint("#2F9E44"))
    }

    @Test func aTileKeepsItsTintAndImageColoursEverywhere() {
        let tinted = ProjectTileStyle(icon: .default, tint: "#8e5bd6")
        #expect(tinted.fill == .tint("#8e5bd6"))
        let image = ProjectTileStyle(icon: .image("tok"), tint: "#8e5bd6", hasImage: true)
        #expect(image.fill == .image)
        #expect(!image.glyphIsWhite)
    }

    /// No decoded image (still loading, removed, failed, undecodable): the default tile, so a bad image never leaves
    /// a blank or odd tile.
    @Test func anImageWithoutDataIsTheDefaultTile() {
        let style = ProjectTileStyle(icon: .image("logo"), tint: "#2F9E44", hasImage: false)
        #expect(style == ProjectTileStyle(icon: .default, tint: "#2F9E44"))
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

@Suite(.timeLimit(.minutes(1))) struct ApprovalButtonsTests {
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
