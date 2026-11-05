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
}
