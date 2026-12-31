import Foundation

/// NDJSON wire between the daemon and the browser host helper (#322).
/// One JSON object per line. Requests carry `id`; replies echo it; events carry `event`.
public struct BrowserHostRequest: Codable, Sendable, Equatable {
    /// Set by the client when sending.
    public var id: Int
    public var op: String
    public var tab: String?
    public var args: [String: String]

    public init(op: String, tab: String? = nil, args: [String: String] = [:]) {
        id = 0
        self.op = op
        self.tab = tab
        self.args = args
    }
}

public struct BrowserHostReply: Codable, Sendable, Equatable {
    public var id: Int
    public var ok: Bool
    public var code: String?
    public var message: String?
    public var result: [String: String]?

    public init(id: Int, ok: Bool, code: String? = nil, message: String? = nil, result: [String: String]? = nil) {
        self.id = id
        self.ok = ok
        self.code = code
        self.message = message
        self.result = result
    }
}

public struct BrowserHostEvent: Codable, Sendable, Equatable {
    public var event: String
    public var tab: String?
    public var data: [String: String]

    public init(event: String, tab: String? = nil, data: [String: String] = [:]) {
        self.event = event
        self.tab = tab
        self.data = data
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        event = try container.decode(String.self, forKey: .event)
        tab = try container.decodeIfPresent(String.self, forKey: .tab)
        data = try container.decodeIfPresent([String: String].self, forKey: .data) ?? [:]
    }
}

public enum BrowserHostMessage: Sendable, Equatable {
    case reply(BrowserHostReply)
    case event(BrowserHostEvent)
}

public enum BrowserHostCodec {
    /// Longest accepted line (32 MiB).
    public static let maxLine = 32 << 20

    private struct Probe: Decodable {
        var event: String?
    }

    /// JSON + `"\n"`.
    public static func encode(_ request: BrowserHostRequest) throws -> Data {
        var data = try JSONEncoder().encode(request)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// `nil` = undecodable. Unknown fields are ignored. A line with an `event` key is an event, else a reply.
    public static func decode(_ line: Data) -> BrowserHostMessage? {
        let decoder = JSONDecoder()
        do {
            let probe = try decoder.decode(Probe.self, from: line)
            if probe.event != nil {
                return .event(try decoder.decode(BrowserHostEvent.self, from: line))
            }
            return .reply(try decoder.decode(BrowserHostReply.self, from: line))
        } catch {
            return nil
        }
    }
}

public enum BrowserHostOp {
    /// First line on a new connection (`args.token`), sent and answered inside `UnixSocketHostLauncher.launch()`.
    public static let auth = "auth"
    /// Second line on a media connection (#317, after `auth`), answered `result.media = "ready"`; see `HostMediaConnection`.
    public static let media = "media"
    public static let hello = "hello"
    public static let tabCreate = "tab.create"
    public static let tabDestroy = "tab.destroy"
    public static let nav = "nav"
    public static let back = "back"
    public static let forward = "forward"
    /// `reload{origin[,fresh:"true"]}`: `fresh` = never from the cache.
    public static let reload = "reload"
    public static let geometry = "geometry"
    public static let input = "input"
    public static let zoom = "zoom"
    public static let screencast = "screencast"
    public static let cdp = "cdp"
    /// `viewer{attached}` (#344): a local viewer shows the tab (native UI goes to it) or none does (policy, window parked).
    public static let viewer = "viewer"
    /// `answer{id, index|paths|allow}` (#344): the viewer's answer to a `menu`/`file`/`permission` request.
    public static let answer = "answer"
    /// `remoteinput{type,…}` (#317): a remote viewer's input, person origin (never flips the tab's origin); copy/cut
    /// answer `result.text`. Args: `BrowserRemoteInput.hostArgs()`.
    public static let remoteInput = "remoteinput"
    /// `appearance{scheme}` (v79): the person's per-tab light/dark override, `scheme` exactly `light`, `dark` or "" (system).
    /// The host sets the media feature over the tab's own DevTools channel, never the agent's `cdp` path: the tab's origin
    /// (host and `BrowserHostClient` mirror) stays as it is. An older host answers `unknownOp`.
    public static let appearance = "appearance"
    /// `site.clear{site}` (#321): the host clears cookies (the site and its subdomains) and http/https storage of `<site>` and
    /// `www.<site>` itself (its own DevTools path, not the agent's `cdp` gate). No tab. Sent only for a person's `browserSites.clear`.
    public static let siteClear = "site.clear"
    /// `inspector.open{}` / `inspector.close{}` (#415, ADR 0003): the person's DevTools inspector of a tab, no args, reply `{}`
    /// (open again = the same surface, close without one = ok). Person path: never flips the tab's origin. The inspector is
    /// a surface `BrowserHostSurface.inspector(of:)`: only `geometry`, `input`, `viewer`, `remoteinput` and media `encode`
    /// address it (anything else `invalidRequest`); its events (`ctx`, `cursor`, `text`, `key.unhandled`,
    /// `inspector.closed`, `popup`, `dialog`, `download.cancelled`) carry the surface id as `tab`.
    public static let inspectorOpen = "inspector.open"
    public static let inspectorClose = "inspector.close"
    /// `element{x,y[,hover]}` / `element{selector[,move][,x,y]}` (#1643, ADR 0069): what is at a point of the page, for the
    /// person's notes; `BrowserElementLookup.hostArgs()`, answered as `BrowserPageLookup`. Person path like `appearance`: never
    /// `cdp`, never for a tool call. A hover lookup a newer one replaced fails with the code `superseded`.
    public static let element = "element"
    public static let superseded = "superseded"
    /// `find{text[,back:"true"]}`: finds in the page and selects a match, answered `{count, active}` (from 1, 0 = none); the
    /// same text steps on, "" ends the search. Person path like `appearance`.
    public static let find = "find"
    /// `capture{}` (#1643): the view as shown, `{type: image/png|image/jpeg, data: base64}` (`BrowserPageCapture`). Person path.
    /// `format: jpeg` (#1666): a smaller picture (quality 60), for a tab about to sleep.
    public static let capture = "capture"
    /// `sleep.check{}` (#1666, ADR 0070): whether unloading the page would lose something: `{input, media, post}`, each "1"
    /// or "0" (typed input, an audio or video element playing, a form's result). Fails while the page loads. Person path.
    public static let sleepCheck = "sleep.check"
    /// `background{on}` (#1667): nobody looks at the tab: the host stops drawing its page (timers and requests go on) until the
    /// next use, answered `{background}` "1" or "0". The host refuses it by itself for a page in use or playing sound.
    public static let background = "background"
    /// `section{url,state}` (#1707, ADR 0073): Percolator's section in the issue page at `url`, `state` = `BrowserIssueSection`'s
    /// JSON; both "" = none. Person path. A host that answered it ok also takes `by` (`BrowserHostRequest.named(by:)`).
    public static let section = "section"
}

/// Inspector surface ids (#415) = host `inspector_secret.h`: `<tab>#inspector`; a host tab id never contains `#` (host
/// `tab.create` refuses it).
public enum BrowserHostSurface {
    public static let inspectorSuffix = "#inspector"

    public static func inspector(of tab: String) -> String { tab + inspectorSuffix }

    /// The owning tab of a surface id, nil for anything else.
    public static func inspectorOwner(_ id: String) -> String? {
        guard id.hasSuffix(inspectorSuffix) else { return nil }
        let tab = String(id.dropLast(inspectorSuffix.count))
        return isValidTabID(tab) ? tab : nil
    }

    public static func isValidTabID(_ id: String) -> Bool { !id.isEmpty && !id.contains("#") }
}

/// `inspector.closed{reason}` (#415): the host ended an inspector on its own (never for `inspector.close`, `tab.destroy`
/// or a quit). A killed frontend renderer arrives as `disconnected` or `inspectorCrashed`, whichever the host saw first.
public enum BrowserHostInspectorClosedReason: String, CaseIterable, Sendable {
    /// The inspected page's renderer.
    case crashed
    /// The frontend's renderer.
    case inspectorCrashed
    /// The frontend's WebSocket ended (accepted once: it cannot reconnect).
    case disconnected
    /// The surface's browser closed without the host asking (a guard; not seen with CEF 156).
    case closed
}

public enum BrowserHostEventName {
    public static let ready = "ready"
    public static let ctx = "ctx"
    public static let title = "title"
    /// `favicon{url,png}` (#398): the page at `url`'s favicon, fetched by the host under the tab's page policy and re-encoded,
    /// `png` = base64 PNG (<= `BrowserFavicon.maxBytes`), "" = none (no candidate, refused, failed, too big).
    public static let favicon = "favicon"
    public static let url = "url"
    public static let loading = "loading"
    /// `history{back,forward,origin,post}` (#1666): what is behind and ahead of the shown page (flat JSON arrays, `[url,
    /// title, …]`, oldest first), as `tab.create` takes it back in `back`/`forward`. On every change.
    public static let history = "history"
    public static let dialog = "dialog"
    public static let popup = "popup"
    public static let downloadCancelled = "download.cancelled"
    public static let cdp = "cdp"
    public static let tabCrashed = "tab.crashed"
    /// A navigation the page started (link, redirect, script) that the host's page policy cancelled: `{url,reason,redirect}`.
    public static let navBlocked = "nav.blocked"
    public static let cursor = "cursor"
    public static let text = "text"
    public static let keyUnhandled = "key.unhandled"
    /// `status{url}`: the hovered or focused link's URL, "" = none (page only).
    public static let status = "status"
    /// `swipe{dir,progress}`: the two-finger history swipe under way (dir back|forward, progress 0...1), then dir "" (page only).
    public static let swipe = "swipe"
    /// Native UI the page asked for (#344), only while a viewer is attached: `menu{kind:context|select,id,x,y,[w,h,font,
    /// selected],items}`, `file{id,mode,[title],[default],exts}`, `permission{id,origin,kinds}` (lists = JSON text).
    public static let menu = "menu"
    public static let file = "file"
    public static let permission = "permission"
    /// The host ended a request itself (detach, timeout, tab closed/crashed, superseded, Chromium dismissed it): `{id}`.
    public static let nativeCancelled = "native.cancelled"
    /// `section.click{by,action:show|start,issue}` (#1707): a click in Percolator's section that the host matched to the input
    /// named `by`.
    public static let sectionClick = "section.click"
    /// Events the host shed: `{count, reason: rate|backlog}` (rate: per tab, tab set; backlog: host-wide, no tab).
    public static let eventsDropped = "events.dropped"
    /// `inspector.closed{reason}` (#415) on the surface id: `BrowserHostInspectorClosedReason`.
    public static let inspectorClosed = "inspector.closed"
    /// Synthesized by `BrowserHostClient` (never sent by the host): a tracked tab whose replay `tab.create` the new host
    /// refused is forgotten, `{reason: <reply code>}` (e.g. `blocked`: an agent tab on a loopback URL).
    public static let tabDropped = "tab.dropped"
    /// Synthesized by `BrowserHostClient` (never sent by the host): the host crashed or failed to launch, `{status:
    /// restarting|fused}`; no tab id. What it reported (context ids, loading) is gone with it; `ready` follows a relaunch.
    public static let hostLost = "host.lost"
}

extension BrowserHostRequest {
    /// `section` for `tab`; nil = none.
    static func section(tab: String, _ section: (url: String, state: String)?) -> BrowserHostRequest {
        BrowserHostRequest(op: BrowserHostOp.section, tab: tab, args: ["url": section?.url ?? "", "state": section?.state ?? ""])
    }

    /// An `input` or `remoteinput` with the name of the person's connection it came from (#1707, 1...20 digits). An older host
    /// refuses the whole input for it: only for one that took a `section`.
    func named(by name: String?) -> BrowserHostRequest {
        var request = self
        request.args["by"] = name
        return request
    }

    public static func sleepCheck(tab: String) -> BrowserHostRequest { BrowserHostRequest(op: BrowserHostOp.sleepCheck, tab: tab) }

    public static func background(tab: String, on: Bool) -> BrowserHostRequest {
        BrowserHostRequest(op: BrowserHostOp.background, tab: tab, args: ["on": on ? "true" : "false"])
    }

    /// `viewer{attached}` (#344) for `tab`.
    public static func viewer(tab: String, attached: Bool) -> BrowserHostRequest {
        BrowserHostRequest(op: BrowserHostOp.viewer, tab: tab, args: ["attached": attached ? "true" : "false"])
    }
}
