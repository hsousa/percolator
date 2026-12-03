import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// Removes the project's browser data for `site` (`browserSites.clear`).
    public func clearBrowserSiteData(project: String, site: String) async throws {
        guard case .accepted = try await send(.browserSitesClear(BrowserSitesClearParams(project: project, site: site))) else {
            throw ClientError.unexpectedResponse
        }
    }
}
