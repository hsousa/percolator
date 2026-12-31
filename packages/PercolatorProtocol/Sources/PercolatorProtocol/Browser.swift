import Foundation

/// One browser tab of a session (#255, protocol 50). The daemon owns `url`, so every client shows the same page; back
/// and forward history stay with the browser host (#319).
/// `appearance` (v79): persisted light/dark override, nil = follow the system.
/// Live fields (#319, protocol 69): the browser host's state of the tab, in daemon memory only (never saved; nil while
/// the host has no tab for it). `contextID` reaches local viewers only (stripped for remote and tool connections).
/// `inspector` (v83, #416): live too, present while the person's DevTools inspector of the tab is open.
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
    /// An agent drove the tab last and no person has taken it over since. Outlasts the agent's turn: `driver` says who
    /// drives now.
    public var agentActive: Bool?
    /// The agent driving the tab now (258, #1679; live): from its first action until its turn ends or a person takes over.
    public var driver: BrowserDriver?
    public var appearance: BrowserAppearance?
    /// The page's favicon (v80, #398) as the browser host re-encoded it: a PNG `BrowserFavicon.isValid` accepts. Persisted;
    /// nil = none reported (clients show the globe).
    public var favicon: Data?
    /// The tab's open inspector (live), nil = none.
    public var inspector: BrowserInspector?
    /// The agent that opened the tab (250, #1644); nil: the person did.
    public var openedBy: AgentID?
    /// The agent the person picked for the tab's notes (250); nil = the default (`NotedTab.noteRecipient`).
    public var notesAgent: AgentID?
    /// How many unsent notes the tab holds (250); nil = none.
    public var noteCount: Int?
    /// The daemon unloaded the hidden page to free memory (254, #1666; live): it loads again when shown or used. nil = not.
    public var asleep: Bool?
    /// The person keeps this tab from sleeping (254); nil = no.
    public var keepAwake: Bool?
    /// The person holds the tab (261, #1680): agents read the page but don't act on it, until handed back. Persisted; nil = no.
    public var held: Bool?

    public init(
        id: BrowserTabID, url: String, title: String? = nil, loading: Bool? = nil, canGoBack: Bool? = nil,
        canGoForward: Bool? = nil, contextID: UInt32? = nil, viewport: BrowserViewport? = nil, agentActive: Bool? = nil,
        appearance: BrowserAppearance? = nil, favicon: Data? = nil, inspector: BrowserInspector? = nil,
        openedBy: AgentID? = nil, notesAgent: AgentID? = nil, noteCount: Int? = nil, asleep: Bool? = nil, keepAwake: Bool? = nil,
        driver: BrowserDriver? = nil, held: Bool? = nil
    ) {
        self.held = held
        self.driver = driver
        self.asleep = asleep
        self.keepAwake = keepAwake
        self.openedBy = openedBy
        self.notesAgent = notesAgent
        self.noteCount = noteCount
        self.inspector = inspector
        self.appearance = appearance
        self.favicon = favicon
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
        case id, url, title, loading, canGoBack, canGoForward, contextID, viewport, agentActive, appearance, favicon, inspector
        case openedBy, notesAgent, noteCount, asleep, keepAwake, driver, held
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
        appearance = (try? container.decodeIfPresent(BrowserAppearance.self, forKey: .appearance)) ?? nil
        favicon = ((try? container.decodeIfPresent(Data.self, forKey: .favicon)) ?? nil).flatMap { BrowserFavicon.isValid($0) ? $0 : nil }
        inspector = (try? container.decodeIfPresent(BrowserInspector.self, forKey: .inspector)) ?? nil
        openedBy = (try? container.decodeIfPresent(AgentID.self, forKey: .openedBy)) ?? nil
        notesAgent = (try? container.decodeIfPresent(AgentID.self, forKey: .notesAgent)) ?? nil
        noteCount = ((try? container.decodeIfPresent(Int.self, forKey: .noteCount)) ?? nil).flatMap { $0 > 0 ? $0 : nil }
        asleep = (try? container.decodeIfPresent(Bool.self, forKey: .asleep)) ?? nil
        keepAwake = (try? container.decodeIfPresent(Bool.self, forKey: .keepAwake)) ?? nil
        driver = (try? container.decodeIfPresent(BrowserDriver.self, forKey: .driver)) ?? nil
        held = (try? container.decodeIfPresent(Bool.self, forKey: .held)) ?? nil
    }
}

/// Who drives a browser tab (258, #1679). `agentID` nil or unreadable: an agent the daemon can't name.
public struct BrowserDriver: Codable, Hashable, Sendable {
    public var agentID: AgentID?

    public init(agentID: AgentID? = nil) { self.agentID = agentID }

    private enum CodingKeys: String, CodingKey { case agentID }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = (try? container.decodeIfPresent(AgentID.self, forKey: .agentID)) ?? nil
    }
}

/// Which view of a browser tab a request or viewer event is about (v83, #416): the page, or its DevTools inspector (a
/// surface of its own, never a `BrowserTab`). nil on the wire = `page`. A request naming an unknown surface fails decoding
/// (never lands on the page); an event's unknown surface reads nil.
public enum BrowserSurface: String, Codable, CaseIterable, Hashable, Sendable {
    case page, inspector
}

/// A tab's open inspector (v83, #416; live, never saved). `contextID`: the inspector surface's `CALayerHost` context
/// (local viewers only, like `BrowserTab.contextID`); nil until the host reported one. Malformed fields read nil.
public struct BrowserInspector: Codable, Hashable, Sendable {
    public var contextID: UInt32?

    public init(contextID: UInt32? = nil) { self.contextID = contextID }

    private enum CodingKeys: String, CodingKey { case contextID }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contextID = (try? container.decodeIfPresent(UInt32.self, forKey: .contextID)) ?? nil
    }
}

/// A browser tab's favicon (#398): the host's PNG re-encoding, at most `maxBytes`. Daemon and clients both check it.
public enum BrowserFavicon {
    /// Host cap `kMaxFaviconPngBytes` (`helpers/browser-host/src/favicon.h`).
    public static let maxBytes = 16 * 1024
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// The PNG signature, something after it, and at most `maxBytes` in all (never decoded here).
    public static func isValid(_ data: Data) -> Bool {
        data.count > signature.count && data.count <= maxBytes && data.prefix(signature.count).elementsEqual(signature)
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
    /// `browser.reload` only (257): load everything again, never from the cache.
    public var ignoringCache: Bool?

    public init(tabID: BrowserTabID, ignoringCache: Bool? = nil) {
        self.tabID = tabID
        self.ignoringCache = ignoringCache
    }
}

/// `browser.navigate` (#319): load `url` (http/https) in the tab's browser host page.
public struct BrowserNavigateParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var url: String
    /// A local file to navigate to as its `file://` page (134, #931, ADR 0022); `url` must be "" with it.
    public var path: String?

    public init(tabID: BrowserTabID, url: String, path: String? = nil) {
        self.tabID = tabID
        self.url = url
        self.path = path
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
    /// v83 (#416): nil = the page.
    public var surface: BrowserSurface?

    public init(
        tabID: BrowserTabID, w: Int, h: Int, scale: Double? = nil, x: Double? = nil, y: Double? = nil, below: Int? = nil,
        surface: BrowserSurface? = nil
    ) {
        self.surface = surface
        self.tabID = tabID
        self.w = w
        self.h = h
        self.scale = scale
        self.x = x
        self.y = y
        self.below = below
    }
}

/// `browser.input` (#319): one person input description. `args` = the browser host's canonical `input` args (local
/// viewers; absent = empty), or (#317, v74) `remote` = a remote viewer's fractional input. Remote connections must send
/// `remote` and no `args` (daemon rule).
public struct BrowserInputParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var args: [String: String]
    public var remote: BrowserRemoteInput?
    /// v83 (#416): nil = the page.
    public var surface: BrowserSurface?
    public init(tabID: BrowserTabID, args: [String: String] = [:], remote: BrowserRemoteInput? = nil, surface: BrowserSurface? = nil) {
        self.tabID = tabID
        self.args = args
        self.remote = remote
        self.surface = surface
    }

    private enum CodingKeys: String, CodingKey { case tabID, args, remote, surface }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tabID = try c.decode(BrowserTabID.self, forKey: .tabID)
        args = try c.decodeIfPresent([String: String].self, forKey: .args) ?? [:]
        remote = try c.decodeIfPresent(BrowserRemoteInput.self, forKey: .remote)
        surface = try c.decodeIfPresent(BrowserSurface.self, forKey: .surface)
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
/// `path` (v129, ADR 0022): a local file to open as a `file://` page instead of `url` (send `url` empty); workspace-relative,
/// absolute or `~/`; the daemon resolves it.
public struct BrowserOpenParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var url: String
    public var region: LayoutRegion?
    /// A local file to open as its `file://` page (129, #929, ADR 0022); `url` must be "" with it.
    public var path: String?

    public init(sessionID: SessionID, url: String, region: LayoutRegion? = nil, path: String? = nil) {
        self.sessionID = sessionID
        self.url = url
        self.region = region
        self.path = path
    }
}

/// A tab page's colour-scheme override (v79). nil on `BrowserTab` = follow the system. Raw values of a newer peer decode as nil
/// where a tab carries one (never fails the tab); a request with an unknown value fails decoding.
public enum BrowserAppearance: String, Codable, Hashable, Sendable {
    case light, dark
}

/// `browser.setAppearance` (v79): set (`light`/`dark`) or clear (nil = follow the system) the tab's override. Answered
/// `.accepted`; the session's `session.upserted` carries the stored value. The daemon applies it to the page.
public struct BrowserSetAppearanceParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var appearance: BrowserAppearance?

    public init(tabID: BrowserTabID, appearance: BrowserAppearance?) {
        self.tabID = tabID
        self.appearance = appearance
    }
}

/// `browser.setKeepAwake` (254, #1666): whether the tab may sleep while hidden. Answered `.accepted`; persisted.
public struct BrowserSetKeepAwakeParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var keepAwake: Bool

    public init(tabID: BrowserTabID, keepAwake: Bool) {
        self.tabID = tabID
        self.keepAwake = keepAwake
    }
}

/// `browser.setHeld` (261, #1680): the person takes the tab (`held`) or hands it back. Answered `.accepted`; persisted.
public struct BrowserSetHeldParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var held: Bool

    public init(tabID: BrowserTabID, held: Bool) {
        self.tabID = tabID
        self.held = held
    }
}

/// `browser.sleepPicture` (254, #1666): the view as it was when the tab fell asleep, shown while its page loads again.
/// `data` nil: none kept (the daemon restarted, or the page is back).
public struct BrowserSleepPicture: Codable, Hashable, Sendable {
    public var data: Data?

    public init(data: Data?) { self.data = data }
}

/// `browser.find` (257): finds `text` in the tab's page, any case, and selects a match. The same text again goes to the next
/// match (`back`: the previous one); empty ends the search. Answered `.browserFound`.
public struct BrowserFindParams: Codable, Hashable, Sendable {
    /// = the host's `kMaxFindText` (UTF-8 bytes).
    public static let maxTextBytes = 1024

    public var tabID: BrowserTabID
    public var text: String
    public var back: Bool?

    /// Text past `maxTextBytes` is cut at a whole character.
    public init(tabID: BrowserTabID, text: String, back: Bool? = nil) {
        self.tabID = tabID
        var bytes = 0
        self.text = String(text.prefix { character in
            bytes += character.utf8.count
            return bytes <= Self.maxTextBytes
        })
        self.back = back
    }
}

/// The matches in the page and the selected one, from 1 (0: none).
public struct BrowserFound: Codable, Hashable, Sendable {
    public var count: Int
    public var active: Int

    public init(count: Int, active: Int) {
        self.count = count
        self.active = active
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

/// A page's context menu or `<select>` popup the browser host relays instead of showing it (#344, protocol 72).
public enum BrowserMenuKind: String, CaseIterable, Codable, Hashable, Sendable { case context, select }

public struct BrowserMenuItem: Codable, Hashable, Sendable {
    public var title: String
    public var enabled: Bool
    public var checked: Bool
    public var separator: Bool
    /// Text the viewer puts on its own pasteboard when this item is chosen (Copy Link, #1228, protocol 176; the browser
    /// host never touches a clipboard). Omitted when nil; malformed or empty decodes nil.
    public var copy: String?

    public init(title: String, enabled: Bool = true, checked: Bool = false, separator: Bool = false, copy: String? = nil) {
        self.title = title
        self.enabled = enabled
        self.checked = checked
        self.separator = separator
        self.copy = copy
    }

    private enum CodingKeys: String, CodingKey { case title, enabled, checked, separator, copy }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        checked = try container.decode(Bool.self, forKey: .checked)
        separator = try container.decode(Bool.self, forKey: .separator)
        copy = (try? container.decodeIfPresent(String.self, forKey: .copy)).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// `x`/`y`: pane points, top-left origin: the click (context) or the `<select>`'s top-left. `<select>` also carries its
/// size (`w`/`h`), font size and the selected item (nil = unknown/none). Answered with the index of an item, -1 =
/// dismissed.
public struct BrowserMenu: Codable, Hashable, Sendable {
    public var id: Int
    public var kind: BrowserMenuKind
    public var x: Double
    public var y: Double
    public var w: Double?
    public var h: Double?
    public var fontSize: Double?
    public var selected: Int?
    public var items: [BrowserMenuItem]

    public init(id: Int, kind: BrowserMenuKind, x: Double, y: Double, w: Double? = nil, h: Double? = nil, fontSize: Double? = nil,
                selected: Int? = nil, items: [BrowserMenuItem]) {
        self.id = id
        self.kind = kind
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.fontSize = fontSize
        self.selected = selected
        self.items = items
    }
}

public enum BrowserFileMode: String, CaseIterable, Codable, Hashable, Sendable { case open, multiple, folder, save }

/// A page's file chooser (#344). `defaultName`: a suggested file name only (never a path of the daemon's Mac);
/// `extensions`: lowercase, no dot, empty = any file. Answered with absolute paths of the viewer's Mac, `[]` = cancelled.
public struct BrowserFileChooser: Codable, Hashable, Sendable {
    public var id: Int
    public var mode: BrowserFileMode
    public var title: String?
    public var defaultName: String?
    public var extensions: [String]

    public init(id: Int, mode: BrowserFileMode, title: String? = nil, defaultName: String? = nil, extensions: [String] = []) {
        self.id = id
        self.mode = mode
        self.title = title
        self.defaultName = defaultName
        self.extensions = extensions
    }
}

/// A page's permission request (#344): `kinds` like `camera`, `microphone`, `geolocation`, `local-fonts`, `other`.
/// Answered allow/deny.
public struct BrowserPermission: Codable, Hashable, Sendable {
    public var id: Int
    public var origin: String
    public var kinds: [String]

    public init(id: Int, origin: String, kinds: [String]) {
        self.id = id
        self.origin = origin
        self.kinds = kinds
    }
}

/// `browser.viewer.attach` (#344): this connection shows (`attached`) or stops showing the tab; while any local
/// connection shows it, the page's native UI comes to it.
public struct BrowserViewerAttachParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var attached: Bool
    /// v83 (#416): nil = the page. The inspector surface has no native UI: attaching places it only.
    public var surface: BrowserSurface?

    public init(tabID: BrowserTabID, attached: Bool, surface: BrowserSurface? = nil) {
        self.tabID = tabID
        self.attached = attached
        self.surface = surface
    }
}

/// The viewer's answer to a native request (#344): exactly one of `{index}` (menu item, -1 = dismissed), `{paths}`
/// (chosen files, `[]` = cancelled), `{allow}` (the person's own permission choice: `false` makes the page's origin
/// denied for good), `{dismiss: true}` (any request, nobody chose: menu/file cancelled, a permission dismissed so the
/// page may ask again; every automatic refusal). Any other shape fails decoding.
public enum BrowserNativeAnswer: Codable, Hashable, Sendable {
    case index(Int)
    case paths([String])
    case allow(Bool)
    case dismiss

    private enum CodingKeys: String, CodingKey { case index, paths, allow, dismiss }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "A native answer has exactly one of index, paths, allow, dismiss"))
        }
        switch key {
        case .index: self = .index(try container.decode(Int.self, forKey: .index))
        case .paths: self = .paths(try container.decode([String].self, forKey: .paths))
        case .allow: self = .allow(try container.decode(Bool.self, forKey: .allow))
        case .dismiss:
            guard try container.decode(Bool.self, forKey: .dismiss) else {
                throw DecodingError.dataCorruptedError(forKey: .dismiss, in: container, debugDescription: "dismiss must be true")
            }
            self = .dismiss
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .index(let index): try container.encode(index, forKey: .index)
        case .paths(let paths): try container.encode(paths, forKey: .paths)
        case .allow(let allow): try container.encode(allow, forKey: .allow)
        case .dismiss: try container.encode(true, forKey: .dismiss)
        }
    }
}

/// `browser.native.answer` (#344): the answer to the tab's request `id` (a `browser.viewer` menu/fileChooser/permission).
public struct BrowserNativeAnswerParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var id: Int
    public var answer: BrowserNativeAnswer

    public init(tabID: BrowserTabID, id: Int, answer: BrowserNativeAnswer) {
        self.tabID = tabID
        self.id = id
        self.answer = answer
    }
}

/// How far a two-finger back/forward swipe over a page is.
public struct BrowserSwipe: Codable, Hashable, Sendable {
    public enum Direction: String, Codable, Hashable, Sendable { case back, forward }

    /// Nil: the swipe is over (let go, or the page took the gesture back).
    public var direction: Direction?
    /// 0...1; 1 = letting go now navigates.
    public var progress: Double

    public init(direction: Direction?, progress: Double) {
        self.direction = direction
        self.progress = progress
    }

    public static let over = BrowserSwipe(direction: nil, progress: 0)
}

/// What the browser host tells the viewer of one tab (#323): never state, never stored. #344 adds the page's native UI
/// requests and their cancellation (the host ended one itself: detach, timeout, crash, superseded).
public enum BrowserViewerKind: Hashable, Sendable {
    /// `cef_cursor_type_t` of the page's cursor (newest wins).
    case cursor(Int)
    /// Caret, selection, composition (newest wins).
    case caret(BrowserCaret)
    /// A command-key the page didn't use (one-shot): the viewer's menus get it.
    case keyUnhandled(BrowserHostKeyUnhandled)
    /// v136: the URL of the link the page's pointer or focus is on, "" = none (newest wins).
    case status(String)
    /// v267: the history swipe under way (newest wins; the last one is `over`).
    case swipe(BrowserSwipe)
    case menu(BrowserMenu)
    case fileChooser(BrowserFileChooser)
    case permission(BrowserPermission)
    /// The request with this id is gone: dismiss its UI without answering.
    case nativeCancelled(Int)
}

/// `browser.viewer` (#323, protocol 71; #344 kinds, 72): `{sessionID, tabID, kind, <kind>: payload}`. Local, non-tool connections only.
public struct BrowserViewerEvent: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: BrowserTabID
    public var kind: BrowserViewerKind
    /// v83 (#416): the surface the cursor/caret/key is from; nil = the page (native UI is always the page's).
    public var surface: BrowserSurface?

    public init(sessionID: SessionID, tabID: BrowserTabID, kind: BrowserViewerKind, surface: BrowserSurface? = nil) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.kind = kind
        self.surface = surface
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID, tabID, kind, surface, cursor, caret, keyUnhandled, status, swipe, menu, fileChooser, permission, nativeCancelled
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        tabID = try container.decode(BrowserTabID.self, forKey: .tabID)
        surface = (try? container.decodeIfPresent(BrowserSurface.self, forKey: .surface)) ?? nil
        switch try container.decode(String.self, forKey: .kind) {
        case "cursor": kind = .cursor(try container.decode(Int.self, forKey: .cursor))
        case "caret": kind = .caret(try container.decode(BrowserCaret.self, forKey: .caret))
        case "keyUnhandled": kind = .keyUnhandled(try container.decode(BrowserHostKeyUnhandled.self, forKey: .keyUnhandled))
        case "status": kind = .status(try container.decode(String.self, forKey: .status))
        case "swipe": kind = .swipe(try container.decode(BrowserSwipe.self, forKey: .swipe))
        case "menu": kind = .menu(try container.decode(BrowserMenu.self, forKey: .menu))
        case "fileChooser": kind = .fileChooser(try container.decode(BrowserFileChooser.self, forKey: .fileChooser))
        case "permission": kind = .permission(try container.decode(BrowserPermission.self, forKey: .permission))
        case "nativeCancelled": kind = .nativeCancelled(try container.decode(Int.self, forKey: .nativeCancelled))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown browser viewer kind \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(tabID, forKey: .tabID)
        try container.encodeIfPresent(surface, forKey: .surface)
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
        case .status(let url):
            try container.encode("status", forKey: .kind)
            try container.encode(url, forKey: .status)
        case .swipe(let swipe):
            try container.encode("swipe", forKey: .kind)
            try container.encode(swipe, forKey: .swipe)
        case .menu(let menu):
            try container.encode("menu", forKey: .kind)
            try container.encode(menu, forKey: .menu)
        case .fileChooser(let chooser):
            try container.encode("fileChooser", forKey: .kind)
            try container.encode(chooser, forKey: .fileChooser)
        case .permission(let permission):
            try container.encode("permission", forKey: .kind)
            try container.encode(permission, forKey: .permission)
        case .nativeCancelled(let id):
            try container.encode("nativeCancelled", forKey: .kind)
            try container.encode(id, forKey: .nativeCancelled)
        }
    }
}
