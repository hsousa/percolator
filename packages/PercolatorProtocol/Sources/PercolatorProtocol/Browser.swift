import Foundation

/// One browser tab of a session (#255, protocol 50). The daemon owns `url`, so every client shows the same page; back
/// and forward history stay with each client.
public struct BrowserTab: Codable, Hashable, Sendable, Identifiable {
    public var id: BrowserTabID
    /// The last main-frame URL a client reported (`browser.update`); empty for a new tab that hasn't loaded a page.
    public var url: String
    /// The page's title, once a client reported one.
    public var title: String?

    public init(id: BrowserTabID, url: String, title: String? = nil) {
        self.id = id
        self.url = url
        self.title = title
    }
}

/// `browser.open`: a new tab (`url` empty), or the session's tab already showing `url`, placed in `region` (nil: `side`)
/// and shown. Answered `.browserTab` with the tab's id; the tab arrives with the session's `session.upserted`.
public struct BrowserOpenParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var url: String
    public var region: LayoutRegion?

    public init(sessionID: SessionID, url: String, region: LayoutRegion? = nil) {
        self.sessionID = sessionID
        self.url = url
        self.region = region
    }
}

/// `browser.update`: a client committed a main-frame navigation, or learned the page's title. Answered `.accepted`; the
/// session's `session.upserted` carries it to every client.
public struct BrowserUpdateParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var url: String
    public var title: String?

    public init(tabID: BrowserTabID, url: String, title: String? = nil) {
        self.tabID = tabID
        self.url = url
        self.title = title
    }
}
