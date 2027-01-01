import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// Lists a folder on the host for Add Project (`host.browse`); nil = the daemon's starting folder for a project added to
    /// `space` (#1725; a daemon before 269 doesn't look at it). Plain request.
    public func browseHost(path: String?, space: SpaceID? = nil) async throws -> HostDirectory {
        guard case .hostDirectory(let directory) = try await send(.hostBrowse(HostBrowseParams(path: path, space: space))) else {
            throw ClientError.unexpectedResponse
        }
        return directory
    }

    /// Whether a cloned or new project can go at `name` in `parent` (`host.checkDestination`, #1725); nothing is created.
    /// `opened`: the folder the person opened, or `parent` once they confirm. Throws `unsupported` before 269.
    public func checkDestination(parent: String, name: String?, opened: String?) async throws -> HostDestination {
        let params = HostDestinationParams(parent: parent, name: name, opened: opened)
        guard case .hostDestination(let destination) = try await send(.hostCheckDestination(params)) else {
            throw ClientError.unexpectedResponse
        }
        return destination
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
