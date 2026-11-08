import CoreText
import Foundation
import SwiftTerm
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct NerdFontGlyphFallbackTests {
    private let provider = NerdFontGlyphFallback.shared

    private func claims(_ value: UInt32) -> Bool {
        guard let scalar = Unicode.Scalar(value) else { return false }
        return provider.placementPolicy(for: scalar) != nil
    }

    private func hasGlyph(_ font: CTFont, _ value: UInt32) -> Bool {
        guard let scalar = Unicode.Scalar(value) else { return false }
        var units = Array(String(scalar).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count)
    }

    /// One scalar per Nerd Fonts glyph set the table covers.
    private static let samples: [String: UInt32] = [
        "Pomicons": 0xE000, "Powerline": 0xE0A0, "Powerline separator": 0xE0B0, "Powerline Extra": 0xE0A3,
        "Powerline Extra separator": 0xE0B4, "Font Awesome Extension": 0xE200, "Weather": 0xE300, "Seti-UI": 0xE5FA,
        "Devicons": 0xE700, "Codicons": 0xEA60, "Font Awesome": 0xF000, "Font Logos": 0xF300, "Octicons": 0xF400,
        "Material": 0xF0001, "IEC power": 0x23FB, "IEC power (2B58)": 0x2B58,
    ]

    @Test func claimsSampleScalarsOfEveryGlyphSet() {
        for (set, value) in Self.samples {
            #expect(claims(value), "\(set) U+\(String(value, radix: 16, uppercase: true))")
        }
    }

    @Test func neverClaimsTextOrUnassignedPrivateUse() {
        for value: UInt32 in [0x20, 0x41, 0x7E, 0xE9, 0x2500, 0x2588, 0x4E2D, 0x3042, 0xAC00, 0x1F600] {
            #expect(!claims(value), "U+\(String(value, radix: 16, uppercase: true))")
        }
        // Private use the font has no glyph for: gaps between sets and past their ends.
        for value: UInt32 in [0xE00B, 0xE0A4, 0xE0C9, 0xE0CB, 0xE0D3, 0xE0D5, 0xE2AA, 0xE3E4, 0xEA89, 0xF386, 0xF534, 0xF8FF, 0xF0000, 0xF1AF1, 0x10_0000] {
            #expect(!claims(value), "U+\(String(value, radix: 16, uppercase: true))")
        }
        // Ordinary Unicode symbols the font also carries keep the system's fallback.
        for value: UInt32 in [0x2630, 0x2665, 0x26A1, 0x276C, 0x2771] {
            #expect(!claims(value), "U+\(String(value, radix: 16, uppercase: true))")
        }
    }

    @Test func separatorsStretchAndIconsFitTheCell() {
        for value: UInt32 in [0xE0B0, 0xE0B1, 0xE0B2, 0xE0B3, 0xE0B4, 0xE0BC, 0xE0C0, 0xE0D2, 0xE0D4] {
            #expect(provider.placementPolicy(for: Unicode.Scalar(value)!)?.placement == .stretch)
        }
        for value: UInt32 in [0xE0A0, 0xE0A3, 0xE0CC, 0xE700, 0xF000, 0xF0001, 0x23FB] {
            #expect(provider.placementPolicy(for: Unicode.Scalar(value)!)?.placement == .icon)
        }
    }

    @Test func bundledFontHasAGlyphForOneScalarPerSet() throws {
        let font = try #require(provider.fallbackFont(forPointSize: 13))
        #expect(CTFontCopyPostScriptName(font) as String == "SymbolsNFM")
        for (set, value) in Self.samples {
            #expect(hasGlyph(font, value), "\(set)")
        }
    }

    /// The table is the font's own cmap (minus the ordinary Unicode symbols it leaves alone): every claimed scalar has
    /// a glyph, and every private-use scalar the font has is claimed.
    @Test func tableMatchesTheBundledFontsCmapExactly() throws {
        let font = try #require(provider.fallbackFont(forPointSize: 13))
        let cmap = CTFontCopyCharacterSet(font) as CharacterSet
        let inFont = { (value: UInt32) in cmap.contains(Unicode.Scalar(value)!) }
        let claimed = NerdFontGlyphFallback.table.flatMap { Array($0.scalars) }
        #expect(claimed.filter { !inFont($0) }.isEmpty)
        let privateUse = (UInt32(0xE000)...0xF8FF).filter(inFont) + (UInt32(0xF0000)...0xF_FFFD).filter(inFont)
        #expect(privateUse.filter { !claims($0) }.isEmpty)
        #expect(claimed.count == privateUse.count + 5) // + IEC power 23FB-23FE, 2B58
        #expect(claimed == claimed.sorted()) // the binary search needs the table sorted and disjoint
        #expect(Set(claimed).count == claimed.count)
    }

    @Test func fallbackFontIsMemoizedPerSize() throws {
        let a = try #require(provider.fallbackFont(forPointSize: 13))
        let b = try #require(provider.fallbackFont(forPointSize: 13))
        let c = try #require(provider.fallbackFont(forPointSize: 16))
        #expect(a === b)
        #expect(a !== c)
        #expect(CTFontGetSize(c) == 16)
        #expect(provider.generation == 1)
    }

    @Test func aMissingOrBrokenFontFileGivesNoFontAndNoCrash() throws {
        let missing = NerdFontGlyphFallback(face: BundledNerdFont.load(URL(fileURLWithPath: "/nonexistent/none.ttf")))
        #expect(missing.fallbackFont(forPointSize: 13) == nil)
        #expect(missing.placementPolicy(for: "\u{E0B0}") != nil) // the table stays; the renderer drops a nil font
        #expect(NerdFontGlyphFallback(face: BundledNerdFont.load(nil)).fallbackFont(forPointSize: 13) == nil)

        let junk = FileManager.default.temporaryDirectory.appending(path: "nerd-junk-\(UUID().uuidString).ttf")
        try Data("not a font".utf8).write(to: junk)
        defer { try? FileManager.default.removeItem(at: junk) }
        #expect(BundledNerdFont.load(junk) == nil)
    }

    @Test func concurrentCallsAgreeOnOneInstancePerSize() async {
        let provider = NerdFontGlyphFallback(face: BundledNerdFont.face)
        let ids = await withTaskGroup(of: [Int: Set<ObjectIdentifier>].self) { group in
            for task in 0 ..< 32 {
                group.addTask {
                    var seen: [Int: Set<ObjectIdentifier>] = [:]
                    for step in 0 ..< 200 {
                        _ = provider.placementPolicy(for: Unicode.Scalar(0xE0A0 + UInt32((task + step) % 64))!)
                        let size = 10 + (task + step) % 4
                        if let font = provider.fallbackFont(forPointSize: CGFloat(size)) {
                            seen[size, default: []].insert(ObjectIdentifier(font))
                        }
                    }
                    return seen
                }
            }
            return await group.reduce(into: [Int: Set<ObjectIdentifier>]()) { total, part in
                for (size, set) in part { total[size, default: []].formUnion(set) }
            }
        }
        #expect(Set(ids.keys) == [10, 11, 12, 13])
        for (size, set) in ids { #expect(set.count == 1, "size \(size)") }
    }
}
