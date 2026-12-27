import PercolatorProtocol

/// A project workspace's Overview (#1635, ADR 0067): main's first tab, never closed or moved. The daemon doesn't know
/// it: `DaemonStore` puts it in the layout of every workspace it mirrors, and takes it out of what it asks
/// (`LayoutOp.withoutOverview`), so tab selection, focus and moves treat it as any other tab.
extension Surface {
    private static let overviewKind = "overview"
    public static let overview = Surface.unknown(kind: overviewKind, id: nil)

    /// The tab itself, or a stored one of its kind (another build's).
    fileprivate var isOverviewKind: Bool {
        if case .unknown(Self.overviewKind, _, _) = self { true } else { false }
    }
}

extension SessionLayout {
    /// Overview first in main, and nowhere else.
    func showingOverview() -> SessionLayout {
        var layout = withoutOverview()
        layout.main.insert(.overview, at: 0)
        return layout
    }

    func withoutOverview() -> SessionLayout {
        var layout = self
        layout.main.removeAll(where: \.isOverviewKind)
        layout.bottom.removeAll(where: \.isOverviewKind)
        layout.side.removeAll(where: \.isOverviewKind)
        return layout
    }
}

extension Session {
    /// Whether it is its project's workspace, as the store mirrors it. Only for a session read from a `DaemonStore`.
    public var isProjectWorkspace: Bool { layout?.main.first == .overview }

    func showingOverview() -> Session {
        var session = self
        session.layout = effectiveLayout.showingOverview()
        return session
    }

    func withoutOverview() -> Session {
        var session = self
        session.layout = layout?.withoutOverview()
        return session
    }
}

extension LayoutOp {
    /// `ops` planned on a layout with Overview, as the daemon counts them: main's indexes without it, none on it.
    static func withoutOverview(_ ops: [LayoutOp]) -> [LayoutOp] {
        ops.compactMap { op in
            switch op {
            case .openTab(let surface, _, _) where surface.isOverviewKind: nil
            case .closeTab(let surface) where surface.isOverviewKind: nil
            case .moveTab(let surface, _, _) where surface.isOverviewKind: nil
            case .openTab(let surface, in: .main, at: let index?): .openTab(surface, in: .main, at: max(0, index - 1))
            case .moveTab(let surface, to: .main, at: let index?): .moveTab(surface, to: .main, at: max(0, index - 1))
            default: op
            }
        }
    }
}
