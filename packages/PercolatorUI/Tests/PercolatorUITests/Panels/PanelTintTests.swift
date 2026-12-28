import Testing
import PercolatorProtocol
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct PanelTintTests {
    private static let extremes = ["#000000", "#FFFFFF", "#FFFF00", "#00FFFF", "#808080", "#0000FF", "#FF0000", "#00FF00"]

    /// Every tint on a 0, 51, ... 255 grid per channel (216), the project presets and the extremes.
    private static var sampled: [String] {
        let steps = stride(from: 0, through: 255, by: 51)
        let grid = steps.flatMap { red in
            steps.flatMap { green in steps.map { blue in String(format: "#%02X%02X%02X", red, green, blue) } }
        }
        return grid + ProjectTint.presets.map(\.hex) + extremes
    }

    @Test func contrastIsTheWCAGRatio() {
        let black = PanelTint.RGB(red: 0, green: 0, blue: 0)
        let white = PanelTint.RGB(red: 1, green: 1, blue: 1)
        #expect(abs(PanelTint.contrast(black, white) - 21) < 0.001)
        #expect(abs(PanelTint.contrast(white, black) - 21) < 0.001)
        #expect(PanelTint.contrast(white, white) == 1)
    }

    @Test(arguments: PanelTint.Appearance.allCases) func textOnTheFillReadsForEveryTint(appearance: PanelTint.Appearance) throws {
        for hex in Self.sampled {
            let pair = PanelTint.pair(hex: hex, appearance: appearance)
            #expect(PanelTint.contrast(pair.text, pair.fill) >= PanelTint.textContrast, "\(hex) \(appearance)")
        }
    }

    @Test(arguments: PanelTint.Appearance.allCases) func theAccentStandsOutFromTheBackgroundForEveryTint(
        appearance: PanelTint.Appearance
    ) {
        for hex in Self.sampled {
            let pair = PanelTint.pair(hex: hex, appearance: appearance)
            let background = PanelTint.background(appearance)
            #expect(PanelTint.contrast(pair.accent, background) >= PanelTint.accentContrast, "\(hex) \(appearance)")
        }
    }

    @Test(arguments: PanelTint.Appearance.allCases) func theFillIsASubtleWashOfTheBackground(appearance: PanelTint.Appearance) {
        for hex in Self.sampled {
            let fill = PanelTint.pair(hex: hex, appearance: appearance).fill
            // A wash, never a solid block: white on the dark background is the strongest, about 2:1.
            #expect(PanelTint.contrast(fill, PanelTint.background(appearance)) < 2.2, "\(hex) \(appearance)")
        }
    }

    @Test func aTintThatAlreadyReadsIsKeptAsIs() throws {
        // Blue (#1C7ED6) is about 3.5:1 on the light background and Amber (#F59F00) about 6.5:1 on the dark one.
        let blue = try #require(TintHex.components("#1C7ED6"))
        #expect(PanelTint.pair(hex: "#1C7ED6", appearance: .light).accent == PanelTint.RGB(blue))
        let amber = try #require(TintHex.components("#F59F00"))
        #expect(PanelTint.pair(hex: "#F59F00", appearance: .dark).accent == PanelTint.RGB(amber))
        // Crimson (#B3122E) is about 5.5:1 on its own light fill.
        let crimson = try #require(TintHex.components("#B3122E"))
        #expect(PanelTint.pair(hex: "#B3122E", appearance: .light).text == PanelTint.RGB(crimson))
    }

    @Test func aTintThatDoesNotReadMovesTowardsBlackInLightAndWhiteInDark() {
        let yellow = PanelTint.pair(hex: "#FFFF00", appearance: .light)
        #expect(yellow.text.red < 1 && yellow.text.green < 1 && yellow.text.blue == 0)
        let navy = PanelTint.pair(hex: "#000080", appearance: .dark)
        #expect(navy.text.red > 0 && navy.text.green > 0 && navy.text.blue > 128.0 / 255)
    }

    @Test(arguments: [nil, "", "nope", "#12345", "#GGGGGG", "1C7ED6"])
    func aMissingOrInvalidTintIsTheNeutralOne(hex: String?) {
        for appearance in PanelTint.Appearance.allCases {
            #expect(PanelTint.pair(hex: hex, appearance: appearance) == PanelTint.pair(hex: PanelTint.neutralHex, appearance: appearance))
        }
    }

    @Test func caseDoesNotMatterAndTheRuleIsStable() {
        for appearance in PanelTint.Appearance.allCases {
            let upper = PanelTint.pair(hex: "#D6336C", appearance: appearance)
            #expect(PanelTint.pair(hex: "#d6336c", appearance: appearance) == upper)
            #expect(PanelTint.pair(hex: "#D6336C", appearance: appearance) == upper)
        }
    }

    @Test func rolesAreDistinctValidTintsWithTheGalleryNames() {
        let hexes = PanelTint.Role.allCases.map(\.hex)
        #expect(Set(hexes).count == hexes.count)
        for hex in hexes { #expect(TintHex.normalized(hex) == hex) }
        #expect(PanelTint.Role.neutral.hex == PanelTint.neutralHex)
        #expect(PanelTint.Role(rawValue: "shiny") == nil)
    }

    @Test(arguments: PanelTint.Appearance.allCases) func roleColoursReadLikeAnyTint(appearance: PanelTint.Appearance) {
        for role in PanelTint.Role.allCases {
            let pair = PanelTint.pair(role: role, appearance: appearance)
            #expect(pair == PanelTint.pair(hex: role.hex, appearance: appearance))
            #expect(PanelTint.contrast(pair.text, pair.fill) >= PanelTint.textContrast, "\(role) \(appearance)")
        }
    }

    @Test func swiftUIColoursResolveForEveryRole() {
        let colors = PanelTint.colors(hex: "#1C7ED6")
        #expect(ProjectTint.hex(from: colors.fill) != nil)
        #expect(ProjectTint.hex(from: colors.text) != nil)
        #expect(ProjectTint.hex(from: colors.accent) != nil)
    }

    /// Colours are remembered (#1673): always the tint's own, however many a program uses.
    @Test func rememberedColoursAreTheTintsOwn() {
        let hexes = (0 ..< 300).map { String(format: "#%06X", $0 * 50_000) }
        let accents = { hexes.map { ProjectTint.hex(from: PanelTint.colors(hex: $0).accent) } }
        let first = accents()
        #expect(accents() == first)
        #expect(Set(first).count > 100)
        #expect(ProjectTint.hex(from: PanelTint.colors(hex: nil).fill) == ProjectTint.hex(from: PanelTint.colors(hex: PanelTint.neutralHex).fill))
    }

    @Test func theNeutralTintIsValidAndBothAppearancesDiffer() {
        #expect(TintHex.normalized(PanelTint.neutralHex) == PanelTint.neutralHex)
        #expect(PanelTint.pair(hex: "#4263EB", appearance: .light) != PanelTint.pair(hex: "#4263EB", appearance: .dark))
    }
}
