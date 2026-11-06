import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `simulator.openTab` (#290): a new simulator tab of `session` showing `udid` (nil: none chosen yet), in `region`
    /// (nil: the daemon's default). Plain request: the tab arrives with `session.upserted`; the answer is its id.
    public func openSimulatorTab(session: SessionID, udid: String?, region: LayoutRegion?) async throws -> SimulatorTabID {
        let params = SimulatorOpenTabParams(sessionID: session, udid: udid, region: region)
        guard case .simulatorTab(let id) = try await send(.simulatorOpenTab(params)) else { throw ClientError.unexpectedResponse }
        return id
    }

    /// `simulator.setTabDevice` (#290): the device `tab` shows. Plain request: the change arrives with `session.upserted`.
    public func setSimulatorTabDevice(_ tab: SimulatorTabID, udid: String, session: SessionID) async throws {
        let params = SimulatorTabDeviceParams(sessionID: session, tabID: tab, udid: udid)
        guard case .accepted = try await send(.simulatorSetTabDevice(params)) else { throw ClientError.unexpectedResponse }
    }
}
