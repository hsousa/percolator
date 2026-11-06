import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `simulator.openTab` (#290): a new tab, or the session's tab already on `udid`, in `region` (nil: side). The id is
    /// this daemon's (`hostID`).
    public func openSimulatorTab(_ params: SimulatorOpenTabParams) async throws -> SimulatorTabID {
        try await store.openSimulatorTab(udid: params.udid, region: params.region ?? .side, in: params.sessionID, newID: SimulatorTabID(host: hostID))
    }

    /// `simulator.setTabDevice` (#290): the device a tab shows.
    public func setSimulatorTabDevice(_ params: SimulatorTabDeviceParams) async throws {
        try await store.setSimulatorTabDevice(params)
    }
}
