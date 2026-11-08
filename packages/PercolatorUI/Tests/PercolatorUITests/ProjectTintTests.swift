import SwiftUI
import Testing
import PercolatorProtocol
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ProjectTintTests {
    @Test func theDarkVariantIsALightenedCopyThatStaysInRange() {
        let crimson = ProjectTint.darkVariant(red: 179.0 / 255, green: 18.0 / 255, blue: 46.0 / 255)
        #expect(crimson.red > 179.0 / 255 && crimson.green > 18.0 / 255 && crimson.blue > 46.0 / 255)
        #expect(crimson.red <= 1 && crimson.green <= 1 && crimson.blue <= 1)
        let white = ProjectTint.darkVariant(red: 1, green: 1, blue: 1)
        #expect(white.red == 1 && white.green == 1 && white.blue == 1)
        let black = ProjectTint.darkVariant(red: 0, green: 0, blue: 0)
        #expect(black.red == 0.25 && black.green == 0.25 && black.blue == 0.25)
    }

    @Test func presetsAreValidDistinctTintsWithCrimsonFirst() {
        #expect(ProjectTint.presets.count == 10)
        #expect(ProjectTint.presets.first?.hex == "#B3122E")
        #expect(Set(ProjectTint.presets.map(\.hex)).count == ProjectTint.presets.count)
        for preset in ProjectTint.presets { #expect(TintHex.normalized(preset.hex) == preset.hex) }
    }

    @Test func aTintBecomesAColourAndBackToTheSameHex() throws {
        for preset in ProjectTint.presets {
            let rgb = try #require(TintHex.components(preset.hex))
            #expect(ProjectTint.hex(from: Color(red: rgb.red, green: rgb.green, blue: rgb.blue)) == preset.hex)
        }
    }

    @Test func anUntintedProjectUsesTheSystemAccentColour() {
        #expect(ProjectTint.color(hex: nil) == .accentColor)
        #expect(ProjectTint.color(hex: "nope") == .accentColor)
        #expect(ProjectTint.color(hex: "#B3122E") != .accentColor)
    }

    @Test func invalidOrMissingTintsFallBackToTheDefaultColour() {
        let fallback = ProjectTint.hex(from: ProjectTint.color(hex: nil))
        #expect(fallback != nil)
        #expect(ProjectTint.hex(from: ProjectTint.color(hex: "nope")) == fallback)
        #expect(ProjectTint.hex(from: ProjectTint.color(hex: "#GGGGGG")) == fallback)
    }

    @Test func thePickerStartsFromTheColourInEffect() {
        #expect(ProjectTint.hex(from: ProjectTint.pickerColor(hex: "#1C7ED6")) == "#1C7ED6")
        // No tint (or an invalid one): the default colour the sidebar shows, never a placeholder.
        let fallback = ProjectTint.hex(from: ProjectTint.color(hex: nil))
        #expect(ProjectTint.hex(from: ProjectTint.pickerColor(hex: nil)) == fallback)
        #expect(ProjectTint.hex(from: ProjectTint.pickerColor(hex: "nope")) == fallback)
    }

    @Test func onlyAMissingOrInvalidTintIsTheDefault() {
        #expect(ProjectTint.isDefault(nil))
        #expect(ProjectTint.isDefault("nope"))
        #expect(!ProjectTint.isDefault("#1C7ED6"))
    }
}
