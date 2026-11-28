#if os(macOS)
import AppKit
import CoreGraphics
import Testing
@testable import PercolatorUI

/// #983: the palette resolves every colour a drawn row paints, per appearance, to the cell's colours.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptPaletteTests {
    nonisolated static let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]

    static let roles: [TextRole] = [.primary, .secondary, .link, .code, .error, .keyword, .string, .comment, .number,
                                    .function, .type, .property, .added, .removed, .waiting]
    static let colours: [TranscriptPalette.Colour] =
        roles.map { .text($0) }
        + ([.primary, .secondary, .tertiary, .error, .waiting, .success, .accent] as [SymbolSlot.Tint]).map { .tint($0) }
        + ([.quaternary, .quaternaryHalf, .waitingWash, .diffAdded, .diffRemoved, .code] as [PieceLayout.FillStyle]).map { .fill($0) }
        + [.rule, .bubble, .chip, .token, .quoteBar, .thoughtBar, .imagePlaceholder, .selection(emphasized: true),
           .selection(emphasized: false)]

    static func srgb(_ color: CGColor) throws -> [Double] {
        let converted = try #require(color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil))
        return try #require(converted.components).map { Double($0) }
    }

    /// Each colour resolves in each appearance to what the AppKit colour is there.
    @Test(arguments: appearances) func everyColourResolvesInTheAppearance(_ name: NSAppearance.Name) throws {
        let appearance = try #require(NSAppearance(named: name))
        let palette = TranscriptPalette.appKit(in: appearance)
        for colour in Self.colours {
            var expected: CGColor?
            appearance.performAsCurrentDrawingAppearance { expected = AppKitTranscriptColours.color(colour).cgColor }
            let resolved = try Self.srgb(palette(colour)), wanted = try Self.srgb(try #require(expected))
            #expect(zip(resolved, wanted).allSatisfy { abs($0 - $1) < 0.002 }, "\(colour) in \(name.rawValue)")
        }
    }

    /// Light and dark differ where the system colours do: the primary text and the code fill.
    @Test func lightAndDarkDiffer() throws {
        let light = TranscriptPalette.appKit(in: NSAppearance(named: .aqua))
        let dark = TranscriptPalette.appKit(in: NSAppearance(named: .darkAqua))
        for colour in [TranscriptPalette.Colour.text(.primary), .fill(.code), .text(.keyword)] {
            #expect(try Self.srgb(light(colour)) != Self.srgb(dark(colour)), "\(colour)")
        }
    }

    /// The queue chip's waiting wash (#1073) is orange at its metric's opacity.
    @Test func theWaitingWashIsTranslucentOrange() throws {
        let palette = TranscriptPalette.appKit(in: NSAppearance(named: .aqua))
        let wash = try Self.srgb(palette(.fill(.waitingWash)))
        try #require(wash.count == 4)
        #expect(abs(wash[3] - TurnActivityMetrics.waitingWashOpacity) < 0.002)
        #expect(wash[0] > wash[2])
    }

    /// The platform-free opacity multiplies a colour's own alpha (#813), never replaces it.
    @Test func opacityMultipliesTheAlpha() {
        let color = CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 0.5)
        let halved = TranscriptPalette.opacity(color, 0.5)
        #expect(abs(halved.alpha - 0.25) < 0.0001)
        #expect(halved.components?.prefix(3) == color.components?.prefix(3))
    }
}
#endif
