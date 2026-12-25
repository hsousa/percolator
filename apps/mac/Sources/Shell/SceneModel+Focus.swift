import PercolatorClient
import PercolatorProtocol

/// Which surface and region keyboard focus belongs to in a session (`ClientSceneState.focus`, resolved on read).
extension SceneModel {
    /// The surface keyboard focus belongs to in `session`: the remembered focus while it is visible (the selected tab of
    /// a region that isn't collapsed), else the main region's selection.
    func focusedSurface(in session: Session) -> Surface? {
        focusedSurface(in: session.id, layout: session.effectiveLayout)
    }

    func focusedSurface(in session: SessionID, layout: SessionLayout) -> Surface? {
        let selection = selection(in: session, layout: layout)
        // The remembered focus only while still open in the layout (`ClientSceneState.focus(in:)`): its cell only.
        if let remembered = rememberedFocus(in: session), let region = layout.region(of: remembered),
           !layout.isCollapsed(region), selection[region] == remembered {
            return remembered
        }
        return selection.main
    }

    /// Whether `surface` should take keyboard focus when it appears (`focusedSurface`). A visible terminal that was never
    /// focused and isn't the main selection does not steal focus.
    func hasFocus(_ surface: Surface, in session: Session) -> Bool {
        focusedSurface(in: session) == surface
    }

    /// Records that `surface` gained focus (only gains are recorded, never losses).
    func setFocus(_ surface: Surface, in session: Session) {
        state.setFocus(surface, in: session)
    }

    /// The region keyboard focus belongs to (#1502, `focusedSurface`): the tab bar with full-contrast titles; main when nothing else has it.
    func focusedRegion(in session: SessionID, layout: SessionLayout) -> LayoutRegion {
        focusedSurface(in: session, layout: layout).flatMap(layout.region(of:)) ?? .main
    }

    /// Keyboard focus is in `region` now (a view there took it): its shown tab is the focused surface. In the region focused
    /// already, a tab about to open (`willOpen`: not in the layout yet) keeps its claim; one in a hidden region loses it, or
    /// showing that region again would tint it.
    func focusEntered(_ region: LayoutRegion, in session: Session) {
        let layout = session.effectiveLayout
        guard let surface = selection(in: session)[region] else { return }
        if focusedRegion(in: session.id, layout: layout) == region {
            guard let remembered = rememberedFocus(in: session.id), layout.region(of: remembered) != nil else { return }
        }
        guard rememberedFocus(in: session.id) != surface else { return }
        setFocus(surface, in: session)
    }
}
