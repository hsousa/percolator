import CoreGraphics
import PercolatorProtocol

/// A detail's actions in its glass bar (#1587, spec "Detail"): indices into its actions, by where each draws.
public struct PanelDetailBar: Equatable, Sendable {
    /// Drawn with its title.
    public var titled: Int?
    /// Drawn as their symbol.
    public var icons: [Int]
    /// The ⋯ menu.
    public var menu: [Int]

    public init(titled: Int?, icons: [Int], menu: [Int]) {
        self.titled = titled
        self.icons = icons
        self.menu = menu
    }

    /// The first primary action, else the first that isn't destructive, keeps its title; the next ones with a symbol are
    /// icons, as many as a detail `width` points wide has room for; the rest, and every other destructive one, go in ⋯.
    public static func layout(_ actions: [PanelAction], width: CGFloat) -> PanelDetailBar {
        let safe = actions.indices.filter { actions[$0].style != .destructive }
        let titled = safe.first { actions[$0].style == .primary } ?? safe.first
        let icons = safe.filter { $0 != titled && actions[$0].symbol?.isEmpty == false }.prefix(maxIcons(width: width))
        return PanelDetailBar(titled: titled, icons: Array(icons), menu: actions.indices.filter { $0 != titled && !icons.contains($0) })
    }

    /// Icons beside the titled action, ⋯ and the window controls.
    static func maxIcons(width: CGFloat) -> Int {
        switch width {
        case ..<360: 0
        case ..<520: 1
        default: 2
        }
    }

    /// The widest the titled action draws, in a detail `width` points wide: what the bar's `others` leave, and enough to
    /// read a word of it.
    static func titledWidth(width: CGFloat, others: CGFloat, spacing: CGFloat) -> CGFloat { max(72, width - others - spacing) }

    /// Whether the title sits on the bar's line, in the room it leaves; else the content starts under the bar.
    static func sharesLine(width: CGFloat, bar: CGFloat) -> Bool { width - bar >= 220 }
}
