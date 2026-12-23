import Foundation
import PercolatorClient

/// The icon of the program running in a terminal (`TerminalInfo.program`, #1393). Pure; `ProgramIconView` draws it.
public enum ProgramIcon: Equatable, Sendable {
    /// An agent CLI: its provider's mark.
    case agent(ProviderIcon)
    case logo(ProgramLogo)
    /// A program without a logo: an SF Symbol on a neutral tile.
    case symbol(String)

    /// The first of `names` (most specific first) with an icon; nil: keep the terminal glyph.
    public static func resolve(_ names: [String]?) -> ProgramIcon? {
        names?.lazy.compactMap(icon(for:)).first
    }

    private static func icon(for name: String) -> ProgramIcon? {
        if ProviderAssets.contains(name) { return .agent(ProviderIcon(assetName: name, symbol: "sparkles")) }
        return ProgramIconTable.icons[name]
    }
}

/// A brand logo: its colour and its path in a 24 x 24 box.
public struct ProgramLogo: Equatable, Sendable {
    /// The first program the table lists for it.
    let id: String
    let rgb: UInt32
    let path: String
}
