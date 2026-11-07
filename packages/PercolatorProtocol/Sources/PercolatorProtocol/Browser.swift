import Foundation

/// One browser tab of a session (#255, protocol 50). The daemon owns `url`, so every client shows the same page; back
/// and forward history stay with each client (WKWebView tabs) or the browser host (#319).
/// Live fields (#319, protocol 69): the browser host's state of the tab, in daemon memory only (never saved; nil while
/// the host has no tab for it). `contextID` reaches local viewers only (stripped for remote and tool connections).
public struct BrowserTab: Codable, Hashable, Sendable, Identifiable {
    public var id: BrowserTabID
    /// The last main-frame URL a client or the browser host reported; empty for a new tab that hasn't loaded a page.
    public var url: String
    /// The page's title, once one was reported.
    public var title: String?
    public var loading: Bool?
    public var canGoBack: Bool?
    public var canGoForward: Bool?
    /// The host's `CALayerHost` context id (local viewers embed it).
    public var contextID: UInt32?
    /// The size the pane that last resized the tab asked for, as the host applied it.
    public var viewport: BrowserViewport?
    /// An agent drove the tab last and no person has taken it over since.
    public var agentActive: Bool?

    public init(
        id: BrowserTabID, url: String, title: String? = nil, loading: Bool? = nil, canGoBack: Bool? = nil,
        canGoForward: Bool? = nil, contextID: UInt32? = nil, viewport: BrowserViewport? = nil, agentActive: Bool? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.loading = loading
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.contextID = contextID
        self.viewport = viewport
        self.agentActive = agentActive
    }

    private enum CodingKeys: String, CodingKey {
        case id, url, title, loading, canGoBack, canGoForward, contextID, viewport, agentActive
    }

    /// `id`/`url` required as before; a malformed live field reads as nil (never fails the tab).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(BrowserTabID.self, forKey: .id)
        url = try container.decode(String.self, forKey: .url)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        loading = (try? container.decodeIfPresent(Bool.self, forKey: .loading)) ?? nil
        canGoBack = (try? container.decodeIfPresent(Bool.self, forKey: .canGoBack)) ?? nil
        canGoForward = (try? container.decodeIfPresent(Bool.self, forKey: .canGoForward)) ?? nil
        contextID = (try? container.decodeIfPresent(UInt32.self, forKey: .contextID)) ?? nil
        viewport = (try? container.decodeIfPresent(BrowserViewport.self, forKey: .viewport)) ?? nil
        agentActive = (try? container.decodeIfPresent(Bool.self, forKey: .agentActive)) ?? nil
    }
}

/// A tab's size in points and its backing scale, as the browser host applied it (#319).
public struct BrowserViewport: Codable, Hashable, Sendable {
    public var w: Int
    public var h: Int
    public var scale: Double

    public init(w: Int, h: Int, scale: Double) {
        self.w = w
        self.h = h
        self.scale = scale
    }
}

/// `browser.tabState` (#319): one tab's full state (persisted and live), newest wins per tab.
public struct BrowserTabState: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tab: BrowserTab

    public init(sessionID: SessionID, tab: BrowserTab) {
        self.sessionID = sessionID
        self.tab = tab
    }
}

/// `browser.back`/`forward`/`reload`/`control` (#319).
public struct BrowserTabTarget: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public init(tabID: BrowserTabID) { self.tabID = tabID }
}

/// `browser.navigate` (#319): load `url` (http/https) in the tab's browser host page.
public struct BrowserNavigateParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var url: String
    public init(tabID: BrowserTabID, url: String) {
        self.tabID = tabID
        self.url = url
    }
}

/// `browser.geometry` (#319): the pane's size in points (1...16384) and backing scale (1...4; nil = the host's window).
/// `x`/`y` (#323, protocol 71): the pane's screen origin (points, bottom-left, `NSWindow.convertToScreen` space; both or
/// neither, |v| <= 1000000), so the host keeps its tab window behind the pane and the caret rect lands in the viewer's
/// screen space. `below`: the viewer's window number (the host orders its tab window just below it).
public struct BrowserGeometryParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var w: Int
    public var h: Int
    public var scale: Double?
    public var x: Double?
    public var y: Double?
    public var below: Int?

    public init(tabID: BrowserTabID, w: Int, h: Int, scale: Double? = nil, x: Double? = nil, y: Double? = nil, below: Int? = nil) {
        self.tabID = tabID
        self.w = w
        self.h = h
        self.scale = scale
        self.x = x
        self.y = y
        self.below = below
    }
}

/// `browser.input` (#319): one person input description, `args` = the browser host's canonical `input` args
/// (`type` key|mouse|scroll and its fields; the daemon validates them).
public struct BrowserInputParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var args: [String: String]
    public init(tabID: BrowserTabID, args: [String: String]) {
        self.tabID = tabID
        self.args = args
    }
}

/// `browser.zoom` (#319): Chromium zoom level, |level| <= 10.
public struct BrowserZoomParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var level: Double
    public init(tabID: BrowserTabID, level: Double) {
        self.tabID = tabID
        self.level = level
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

/// A range in the focused editable's text (UTF-16 units) (#323).
public struct BrowserTextRange: Codable, Hashable, Sendable {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }
}

/// The page's text state for the viewer's input system (#323): caret rect in screen points (bottom-left origin), the
/// selection and the composition (nil = none).
public struct BrowserCaret: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var sel: BrowserTextRange?
    public var marked: BrowserTextRange?

    public init(x: Double, y: Double, w: Double, h: Double, sel: BrowserTextRange? = nil, marked: BrowserTextRange? = nil) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.sel = sel
        self.marked = marked
    }
}

/// What the browser host tells the viewer of one tab (#323): never state, never stored.
public enum BrowserViewerKind: Hashable, Sendable {
    /// `cef_cursor_type_t` of the page's cursor (newest wins).
    case cursor(Int)
    /// Caret, selection, composition (newest wins).
    case caret(BrowserCaret)
    /// A command-key the page didn't use (one-shot): the viewer's menus get it.
    case keyUnhandled(BrowserHostKeyUnhandled)
}

/// `browser.viewer` (#323, protocol 71): `{sessionID, tabID, kind, <kind>: payload}`. Local, non-tool connections only.
public struct BrowserViewerEvent: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: BrowserTabID
    public var kind: BrowserViewerKind

    public init(sessionID: SessionID, tabID: BrowserTabID, kind: BrowserViewerKind) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey { case sessionID, tabID, kind, cursor, caret, keyUnhandled }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        tabID = try container.decode(BrowserTabID.self, forKey: .tabID)
        switch try container.decode(String.self, forKey: .kind) {
        case "cursor": kind = .cursor(try container.decode(Int.self, forKey: .cursor))
        case "caret": kind = .caret(try container.decode(BrowserCaret.self, forKey: .caret))
        case "keyUnhandled": kind = .keyUnhandled(try container.decode(BrowserHostKeyUnhandled.self, forKey: .keyUnhandled))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown browser viewer kind \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(tabID, forKey: .tabID)
        switch kind {
        case .cursor(let type):
            try container.encode("cursor", forKey: .kind)
            try container.encode(type, forKey: .cursor)
        case .caret(let caret):
            try container.encode("caret", forKey: .kind)
            try container.encode(caret, forKey: .caret)
        case .keyUnhandled(let key):
            try container.encode("keyUnhandled", forKey: .kind)
            try container.encode(key, forKey: .keyUnhandled)
        }
    }
}
