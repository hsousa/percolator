import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `browser.open` (#255): a new tab (`url` empty) or the session's tab already on `url`, in `SessionLayout.openingRegion` (#666: siblings, else `region`, else side).
    /// The id is this daemon's (`hostID`).
    /// `openedBy`: the agent whose tool asked (#1644).
    public func openBrowser(_ params: BrowserOpenParams, openedBy agent: AgentID? = nil) async throws -> BrowserTabID {
        try await store.openBrowserTab(url: params.url, region: params.region, in: params.sessionID, newID: BrowserTabID(host: hostID), openedBy: agent)
    }

    /// `browser.setAppearance` (v79): stores the tab's light/dark override (`BrowserService` applies it to the page).
    public func setBrowserAppearance(_ params: BrowserSetAppearanceParams) async throws {
        try await store.setBrowserAppearance(params)
    }
}
