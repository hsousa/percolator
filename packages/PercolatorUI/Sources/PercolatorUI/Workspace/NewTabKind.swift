import Foundation
import PercolatorProtocol

/// What iOS's New Tab ▸ (#435, a title menu submenu since #1284) creates, and the ops that place it. More kinds join as
/// their iOS surfaces land.
public enum NewTabKind: String, CaseIterable, Sendable, Identifiable {
    case terminal, diff, files, simulator, browser

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .terminal: String(localized: "Terminal", bundle: #bundle)
        case .diff: String(localized: "Diff", bundle: #bundle)
        case .files: String(localized: "Files", bundle: #bundle)
        case .simulator: String(localized: "Simulator", bundle: #bundle)
        case .browser: String(localized: "Browser", bundle: #bundle)
        }
    }

    /// The symbol its tabs show (`TabPresentation`).
    public var symbol: String {
        switch self {
        case .terminal: "apple.terminal"
        case .diff: "plusminus"
        case .files: "folder"
        case .simulator: "iphone"
        case .browser: "globe"
        }
    }

    /// The tab it opens; nil for a terminal, simulator or browser (the daemon makes its id).
    public var surface: Surface? {
        switch self {
        case .terminal, .simulator, .browser: nil
        case .diff: .diff
        case .files: .files
        }
    }

    /// A session holds one Diff and one Files tab: not offered while open. Terminals always.
    public func isAvailable(in layout: SessionLayout) -> Bool {
        guard let surface else { return true }
        return layout.region(of: surface) == nil
    }

    /// Where it opens (#1082: palette rows, key commands; #1284: New Tab ▸, iOS never picks an area): Diff/Files/Simulator/Browser per
    /// `SessionLayout.openingRegion`; a terminal where `terminal.open` puts it.
    public func openingRegion(in layout: SessionLayout) -> LayoutRegion {
        // A new simulator tab: beside its siblings, else its kind's default (any id: it isn't in the layout yet).
        if self == .simulator { return layout.openingRegion(for: .simulator(SimulatorTabID(host: HostID(rawValue: "local")))) }
        if self == .browser { return layout.openingRegion(for: .browser(BrowserTabID(host: HostID(rawValue: "local")))) }
        // A terminal: the daemon adds it to bottom, the terminal kind's `Surface.defaultRegion` (pinned by NewTabTests).
        return surface.map { layout.openingRegion(for: $0) } ?? .bottom
    }

    /// Diff/Files: open in `region`, revealing a collapsed side/bottom. [] for a terminal (`terminal.open`, then
    /// `placeTerminalOps`) or a tab already open.
    public func openOps(in region: LayoutRegion, layout: SessionLayout) -> [LayoutOp] {
        guard let surface, isAvailable(in: layout) else { return [] }
        return [.openTab(surface, in: region, at: nil)] + Self.reveal(region, in: layout)
    }

    /// After `terminal.open` (the daemon puts the new terminal last in bottom, leaving bottom's collapse as it was):
    /// moves it to `region` when another was picked, and reveals the target. `layout` is the one before the open.
    public static func placeTerminalOps(_ terminal: Surface, in region: LayoutRegion, layout: SessionLayout) -> [LayoutOp] {
        let move: [LayoutOp] = region == .bottom ? [] : [.moveTab(terminal, to: region, at: nil)]
        return move + reveal(region, in: layout)
    }

    private static func reveal(_ region: LayoutRegion, in layout: SessionLayout) -> [LayoutOp] {
        region != .main && layout.isCollapsed(region) ? [.setCollapsed(region, false)] : []
    }
}

/// What a tab without an iOS surface yet shows (#435; every kind but the agent, #982): never a blank view. Pure, so the
/// copy is tested.
public struct SurfacePlaceholder: Equatable, Sendable {
    public let title: String
    public let symbol: String
    public let message: String

    public init(surface: Surface, session: Session, hostName: String) {
        let tab = TabPresentation(surface: surface, session: session)
        title = tab.title
        symbol = tab.symbol
        let kind = Self.kindName(surface)
        message = kind.isEmpty
            ? String(localized: "These tabs aren’t on iOS yet. Open this session on \(hostName) to use it.", bundle: #bundle)
            : String(localized: "\(kind) tabs aren’t on iOS yet. Open this session on \(hostName) to use it.", bundle: #bundle)
    }

    private static func kindName(_ surface: Surface) -> String {
        switch surface {
        case .agent: String(localized: "Agent", bundle: #bundle)
        case .terminal: String(localized: "Terminal", bundle: #bundle)
        case .diff: String(localized: "Diff", bundle: #bundle)
        case .files: String(localized: "Files", bundle: #bundle)
        case .settings: String(localized: "Settings", bundle: #bundle)
        case .tasks: String(localized: "Background Tasks", bundle: #bundle)
        case .browser: String(localized: "Browser", bundle: #bundle)
        case .simulator: String(localized: "Simulator", bundle: #bundle)
        case .preview: String(localized: "Preview", bundle: #bundle)
        case .panel: String(localized: "Panel", bundle: #bundle)
        case .unknown(let kind, _, _): kind
        }
    }
}
