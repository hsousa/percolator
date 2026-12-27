import CoreGraphics

/// How the Diff tab lays itself out (#441): `standard` = the Mac's (and an iPad's at regular width); `compact` = an
/// iPhone's: navigator as a sheet, a slim bar with a ⋯ menu, 44 pt card headers without folders. Pure.
public enum DiffSurfaceLayout: Equatable, Sendable {
    case standard
    case compact

    /// The least size of a touch target (Apple's 44 pt).
    public static let touchTarget: CGFloat = 44

    /// The navigator opens as a sheet (never beside or over the cards).
    public var navigatorIsSheet: Bool { self == .compact }

    /// A card header's least height (a touch target); nil: as tall as its content.
    public var headerMinHeight: CGFloat? { self == .compact ? Self.touchTarget : nil }

    /// The header names the file's folder (the sheet's tree does at compact width).
    public var showsFolder: Bool { self == .standard }

    /// The header's ↗︎ Open (compact: only on expanded cards; the long-press menu has it too).
    public func showsOpen(collapsed: Bool) -> Bool { self == .standard || !collapsed }
}

/// A card's long-press menu at compact width (#441). Pure.
public enum DiffCardMenu {
    public enum Item: Equatable, Sendable {
        case open
        case markViewed
        case markNotViewed
        case copyPath
    }

    public static func items(isViewed: Bool, canOpen: Bool, canCopyPath: Bool) -> [Item] {
        (canOpen ? [.open] : []) + [isViewed ? .markNotViewed : .markViewed] + (canCopyPath ? [.copyPath] : [])
    }
}

public extension DiffReviewState {
    /// A new review for a surface laid out as `layout`: Wrap Lines starts on at compact width.
    init(layout: DiffSurfaceLayout, offersSession: Bool = true) {
        self.init(wrapLines: layout == .compact, offersSession: offersSession)
    }

    /// The navigator's mode in a `layout` surface `width` wide: a compact surface shows it only as its sheet.
    func navigatorMode(width: CGFloat, layout: DiffSurfaceLayout) -> NavigatorMode {
        layout.navigatorIsSheet ? .hidden : navigatorMode(width: width)
    }

    /// A file picked in the compact navigator sheet: the cards go there (the sheet closes itself).
    mutating func pickInSheet(_ path: String) {
        scrollTarget = path
    }
}
