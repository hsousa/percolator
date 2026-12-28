import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `simulator.openTab` (#290): a new tab, or the session's tab already on `udid`, in `SessionLayout.openingRegion` (#666: siblings, else `region`, else side). The id is
    /// this daemon's (`hostID`).
    public func openSimulatorTab(_ params: SimulatorOpenTabParams, openedBy agent: AgentID? = nil) async throws -> SimulatorTabID {
        try await store.openSimulatorTab(udid: params.udid, region: params.region, in: params.sessionID, newID: SimulatorTabID(host: hostID), openedBy: agent)
    }

    /// `preview.open` (#475): a new tab, or the session's tab already on `path` (the read scope's stored form,
    /// `FileService.previewPath`), in `SessionLayout.openingRegion` (#666: siblings, else `region`, else side). The id is this daemon's (`hostID`).
    public func openPreviewTab(path: String, region: LayoutRegion?, in session: SessionID) async throws -> PreviewTab {
        try await store.openPreviewTab(path: path, region: region, in: session, newID: PreviewTabID(host: hostID))
    }

    /// `panel.open` (#1416): the session's tab of `panel` with `props`, placed and shown.
    public func openPanelTab(_ params: PanelOpenParams) async throws -> PanelTab {
        try await store.openPanelTab(
            panel: params.panel, props: params.props, region: params.region, in: params.sessionID, newID: PanelTabID(host: hostID))
    }

    /// `panel.setState` (#1416): a panel tab's toolbar values.
    @discardableResult
    public func setPanelState(_ params: PanelSetStateParams) async throws -> PanelTab {
        try await store.setPanelState(params)
    }

    /// `simulator.setTabDevice` (#290): the device a tab shows.
    public func setSimulatorTabDevice(_ params: SimulatorTabDeviceParams) async throws {
        try await store.setSimulatorTabDevice(params)
    }
}
