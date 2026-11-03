import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `browser.open` (#255): a new tab (`url` empty) or the session's tab already on `url`, in `region` (nil: the
    /// daemon's default, side). Plain request: the tab arrives with the session's event; the answer is its id.
    public func openBrowser(session: SessionID, url: String, region: LayoutRegion?) async throws -> BrowserTabID {
        guard case .browserTab(let id) = try await send(.browserOpen(BrowserOpenParams(sessionID: session, url: url, region: region))) else {
            throw ClientError.unexpectedResponse
        }
        return id
    }

    /// `browser.update` (#255): a navigation this client committed, or the page's title (`BrowserSync` decides when).
    public func updateBrowser(_ params: BrowserUpdateParams) async throws {
        guard case .accepted = try await send(.browserUpdate(params)) else { throw ClientError.unexpectedResponse }
    }
}
