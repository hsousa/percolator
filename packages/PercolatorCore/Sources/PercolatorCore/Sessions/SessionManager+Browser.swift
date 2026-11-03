import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `browser.open` (#255): a new tab (`url` empty) or the session's tab already on `url`, in `region` (nil: side).
    /// The id is this daemon's (`hostID`).
    public func openBrowser(_ params: BrowserOpenParams) async throws -> BrowserTabID {
        try await store.openBrowserTab(url: params.url, region: params.region ?? .side, in: params.sessionID, newID: BrowserTabID(host: hostID))
    }

    /// `browser.update` (#255): a client's committed navigation or the page's title.
    public func updateBrowser(_ params: BrowserUpdateParams) async throws {
        try await store.updateBrowserTab(params)
    }
}
