import CoreText
import Foundation
import SwiftTerm
import Synchronization

/// The bundled Symbols Nerd Font Mono (Nerd Fonts v3.5.1, SIL OFL 1.1, `Resources/Fonts/SymbolsNerdFontMono-LICENSE.txt`):
/// symbols only, so it serves as the glyph fallback behind whatever terminal font is chosen (#125).
enum BundledNerdFont {
    /// CoreText fonts and descriptors are immutable and documented thread-safe; CoreText doesn't mark them `Sendable`.
    struct Face: @unchecked Sendable {
        let descriptor: CTFontDescriptor
    }

    static let url = Bundle.module.url(forResource: "SymbolsNerdFontMono-Regular", withExtension: "ttf")

    /// Loaded and registered once per process (process scope, never installed system-wide); nil when the resource is
    /// missing or unreadable.
    static let face: Face? = load(url)

    /// The font at `url`, registered for this process. Registration failing (already registered: tests, a second
    /// bundle) doesn't matter: the font is created from the file's own descriptor, never looked up by name.
    static func load(_ url: URL?) -> Face? {
        guard let url,
              let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first
        else { return nil }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return Face(descriptor: descriptor)
    }
}

/// SwiftTerm's glyph fallback (`TerminalView.glyphFallbackProvider`): Nerd Font icons and Powerline separators the
/// chosen terminal font lacks are drawn from `BundledNerdFont`. SwiftTerm asks only for scalars this claims, and only
/// after the chosen font was found to lack the glyph, so a patched font keeps priority. Thread-safe (the render thread
/// calls it): the table is immutable, the per-size fonts sit behind a lock.
final class NerdFontGlyphFallback: TerminalGlyphFallbackProvider {
    static let shared = NerdFontGlyphFallback(face: BundledNerdFont.face)

    enum Kind: Sendable {
        /// Fit inside the cell, aspect kept (icons).
        case icon
        /// Fill the cell exactly (Powerline separators, so segments join without gaps).
        case stretch
    }

    struct Entry: Sendable {
        let first: UInt32
        let last: UInt32
        let kind: Kind
        var scalars: ClosedRange<UInt32> { first ... last }
    }

    /// Exactly the scalars `SymbolsNerdFontMono-Regular.ttf` v3.5.1 maps (its cmap, read with CoreText), sorted; a
    /// test pins it against the font both ways. Never whole private-use blocks: an application's own PUA glyphs keep
    /// theirs. Left out though the font has them: U+2630, U+2665, U+26A1, U+276C-2771 (ordinary Unicode symbols the
    /// system's fallback already draws). Refresh this table with the font.
    static let table: [Entry] = [
        Entry(first: 0x23FB, last: 0x23FE, kind: .icon), // IEC power symbols
        Entry(first: 0x2B58, last: 0x2B58, kind: .icon), // IEC power symbols
        Entry(first: 0xE000, last: 0xE00A, kind: .icon), // Pomicons
        Entry(first: 0xE0A0, last: 0xE0A3, kind: .icon), // Powerline (branch, LN, lock) + Powerline Extra (column)
        Entry(first: 0xE0B0, last: 0xE0C8, kind: .stretch), // Powerline separators E0B0-E0B3 + Powerline Extra
        Entry(first: 0xE0CA, last: 0xE0CA, kind: .stretch), // Powerline Extra
        Entry(first: 0xE0CC, last: 0xE0D1, kind: .icon), // Powerline Extra (honeycomb, lego: shapes, not separators)
        Entry(first: 0xE0D2, last: 0xE0D2, kind: .stretch), // Powerline Extra
        Entry(first: 0xE0D4, last: 0xE0D4, kind: .stretch), // Powerline Extra
        Entry(first: 0xE0D6, last: 0xE0D7, kind: .stretch), // Powerline Extra
        Entry(first: 0xE200, last: 0xE2A9, kind: .icon), // Font Awesome Extension
        Entry(first: 0xE300, last: 0xE3E3, kind: .icon), // Weather
        Entry(first: 0xE5FA, last: 0xE6BB, kind: .icon), // Seti-UI + custom
        Entry(first: 0xE700, last: 0xE958, kind: .icon), // Devicons
        Entry(first: 0xEA60, last: 0xEA88, kind: .icon), // Codicons
        Entry(first: 0xEA8A, last: 0xEA8C, kind: .icon), // Codicons
        Entry(first: 0xEA8F, last: 0xEAC7, kind: .icon), // Codicons
        Entry(first: 0xEAC9, last: 0xEAC9, kind: .icon), // Codicons
        Entry(first: 0xEACC, last: 0xEB09, kind: .icon), // Codicons
        Entry(first: 0xEB0B, last: 0xEB4E, kind: .icon), // Codicons
        Entry(first: 0xEB50, last: 0xEC5E, kind: .icon), // Codicons
        Entry(first: 0xEC60, last: 0xEC84, kind: .icon), // Codicons
        Entry(first: 0xED00, last: 0xEFCF, kind: .icon), // Font Awesome
        Entry(first: 0xF000, last: 0xF2FF, kind: .icon), // Font Awesome
        Entry(first: 0xF300, last: 0xF385, kind: .icon), // Font Logos
        Entry(first: 0xF400, last: 0xF533, kind: .icon), // Octicons
        Entry(first: 0xF0001, last: 0xF1AF0, kind: .icon), // Material Design
    ]

    private static let iconPolicy = TerminalGlyphPlacementPolicy(placement: .icon)
    private static let stretchPolicy = TerminalGlyphPlacementPolicy(placement: .stretch)

    /// The data and font never change in a process.
    let generation: UInt64 = 1

    private let face: BundledNerdFont.Face?
    private let fonts = Mutex<[CGFloat: SizedFont]>([:])

    /// See `BundledNerdFont.Face`.
    private struct SizedFont: @unchecked Sendable {
        let font: CTFont
    }

    /// `face` nil (the font failed to load): no fallback fonts, so SwiftTerm draws as if there were no provider.
    init(face: BundledNerdFont.Face?) {
        self.face = face
    }

    func placementPolicy(for scalar: Unicode.Scalar) -> TerminalGlyphPlacementPolicy? {
        guard let kind = Self.kind(of: scalar.value) else { return nil }
        switch kind {
        case .icon: return Self.iconPolicy
        case .stretch: return Self.stretchPolicy
        }
    }

    /// One stable instance per size (SwiftTerm's caches key on font identity). Sizes come from the terminal font
    /// setting, so the cache stays a handful of entries.
    func fallbackFont(forPointSize size: CGFloat) -> CTFont? {
        guard let face else { return nil }
        return fonts.withLock { fonts in
            if let sized = fonts[size] { return sized }
            let sized = SizedFont(font: CTFontCreateWithFontDescriptor(face.descriptor, size, nil))
            fonts[size] = sized
            return sized
        }.font
    }

    /// Binary search: the last entry starting at or before `value`, if it covers it.
    static func kind(of value: UInt32) -> Kind? {
        var low = 0
        var high = table.count
        while low < high {
            let mid = (low + high) / 2
            if table[mid].first <= value { low = mid + 1 } else { high = mid }
        }
        guard low > 0, value <= table[low - 1].last else { return nil }
        return table[low - 1].kind
    }
}
