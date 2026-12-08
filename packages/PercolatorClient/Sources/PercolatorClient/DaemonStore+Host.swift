import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// Lists a folder on the host for Add Project (`host.browse`); nil = the daemon's starting folder. Plain request.
    public func browseHost(path: String?) async throws -> HostDirectory {
        guard case .hostDirectory(let directory) = try await send(.hostBrowse(HostBrowseParams(path: path))) else {
            throw ClientError.unexpectedResponse
        }
        return directory
    }

    /// `host.setSetting` (#212): one allowlisted key (`HostSettingKey`). Plain request: the new values arrive with the
    /// `host.settings` event (`hostSettings`), never from the answer. Throws the daemon's `ProtocolError` (`invalidRequest`
    /// for an unknown key or bad value).
    public func setHostSetting(_ key: String, _ value: HostSettingValue) async throws {
        guard case .accepted = try await send(.hostSetSetting(HostSettingParams(key: key, value: value))) else {
            throw ClientError.unexpectedResponse
        }
    }

    /// `host.setUserShims` (#1011): installs or removes the user-level `xcslot` shims. Plain request: the new
    /// `userShimsInstalled` arrives with the `host.settings` event. Throws the daemon's `ProtocolError` (`invalidRequest`
    /// when a file there isn't xcslot's, `internalError` when `xcslot` can't be run).
    public func setUserShims(installed: Bool) async throws {
        guard case .accepted = try await send(.hostSetUserShims(HostUserShimsParams(installed: installed))) else {
            throw ClientError.unexpectedResponse
        }
    }
}

extension DaemonStore {
    /// `project.simulatorServices` (#1323): the project root checkout's slimmed simulator services, after writing
    /// `set`/`unset` into the project's shared `.percolator.json` (nil/empty: a read). Throws `unsupported` before 186.
    public func projectSimulatorServices(
        _ id: ProjectID, set: [String: Bool]? = nil, unset: [String]? = nil
    ) async throws -> SimulatorServicesState {
        let params = ProjectSimulatorServicesParams(projectID: id, set: set, unset: unset)
        guard case .simulatorServices(let state) = try await send(.projectSimulatorServices(params)) else {
            throw ClientError.unexpectedResponse
        }
        return state
    }
}
