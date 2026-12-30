import Foundation
import PercolatorProtocol

/// A session's browser tabs (#255): what `browser.open` and the host's url/title reports do, and which tabs a layout `closeTab`
/// removes. Pure: `StateStore` persists the result and publishes it once.
enum BrowserTabs {
    static let maxTabs = 32
    static let maxURLBytes = 8192
    static let maxTitleCharacters = 512

    /// An http(s) URL with a host or a canonical `file:///` URL (ADR 0022), at most `maxURLBytes`; empty only for a new
    /// tab (`allowEmpty`). Clients normalise what the person typed before sending it.
    static func validate(url: String, allowEmpty: Bool) throws {
        if url.isEmpty {
            guard allowEmpty else { throw ProtocolError(code: .invalidRequest, message: "A browser tab needs an address") }
            return
        }
        guard url.utf8.count <= maxURLBytes, let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased() else {
            throw refused
        }
        if scheme == "file" {
            guard isLocalFile(url), (parsed.host() ?? "").isEmpty, !url.contains("\\") else { throw refused }
            return
        }
        guard scheme == "http" || scheme == "https", let host = parsed.host(), !host.isEmpty else { throw refused }
    }

    /// Chromium's canonical local file form: `file:///…` (scheme case-insensitive, empty host).
    static func isLocalFile(_ url: String) -> Bool {
        url.utf8.count > 7 && url.prefix(5).lowercased() == "file:" && url.dropFirst(5).hasPrefix("///")
    }

    /// Two local file URLs naming one file however each escapes its path (Foundation builds `browser.open` `path`'s,
    /// the host commits Chromium's).
    static func sameLocalFile(_ a: String, _ b: String) -> Bool {
        // Not `URL(string:)`: it refuses characters Chromium leaves unescaped (`[`, `]`).
        func path(_ url: String) -> String? { String(url.dropFirst(7).prefix { $0 != "?" && $0 != "#" }).removingPercentEncoding }
        guard isLocalFile(a), isLocalFile(b), let left = path(a) else { return false }
        return left == path(b)
    }

    private static let refused = ProtocolError(
        code: .invalidRequest, message: "Only http, https and local file addresses open in a browser tab")

    /// Trimmed, at most `maxTitleCharacters`; blank is nil.
    /// `url` up to its `#`.
    static func withoutFragment(_ url: String) -> Substring {
        url.prefix { $0 != "#" }
    }

    static func cleanTitle(_ title: String?) -> String? {
        guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxTitleCharacters))
    }

    /// A new tab `newID` (always for an empty `url`), or (`reusing`) the session's tab already showing `url`. A tab the layout
    /// doesn't show yet is opened right after the `opener` tab, else at the end of the `openingRegion` for `named`; the region the tab is in is un-collapsed.
    static func open(
        url: String, region named: LayoutRegion?, in session: Session, newID: BrowserTabID, reusing: Bool = true,
        after opener: BrowserTabID? = nil, openedBy agent: AgentID? = nil
    ) throws -> (session: Session, tab: BrowserTabID) {
        try validate(url: url, allowEmpty: true)
        var result = session
        var tabs = session.browserTabs ?? []
        let id: BrowserTabID
        if reusing, !url.isEmpty, let existing = tabs.first(where: { $0.url == url || sameLocalFile($0.url, url) }) {
            id = existing.id
        } else {
            guard tabs.count < maxTabs else {
                throw ProtocolError(code: .invalidRequest, message: "A session holds at most \(maxTabs) browser tabs")
            }
            id = newID
            tabs.append(BrowserTab(id: newID, url: url, openedBy: agent))
            result.browserTabs = tabs
        }
        let surface = Surface.browser(id)
        var layout = session.effectiveLayout
        let target: LayoutRegion
        if let placed = layout.region(of: surface) {
            target = placed
        } else if let opener = opener.map(Surface.browser), let beside = layout.region(of: opener),
                  let index = layout.surfaces(in: beside).firstIndex(of: opener) {
            // A page's new window goes right after the tab that asked for it, in that tab's region.
            target = beside
            layout = try LayoutEngine.apply(.openTab(surface, in: beside, at: index + 1), to: layout, in: result)
        } else {
            // #666: siblings, else `named`, else side (`SessionLayout.openingRegion`).
            target = layout.openingRegion(for: surface, named: named)
            layout = try LayoutEngine.apply(.openTab(surface, in: target, at: nil), to: layout, in: result)
        }
        if layout.isCollapsed(target) {
            layout = try LayoutEngine.apply(.setCollapsed(target, false), to: layout, in: result)
        }
        if layout != session.effectiveLayout { result.layout = layout }
        return (result, id)
    }

    /// What the browser host reported for a tab (`BrowserService`): a committed URL, or the page's title.
    struct Update: Equatable, Sendable {
        var tabID: BrowserTabID
        var url: String
        var title: String?
    }

    /// A commit (no `title`) stores the URL (never empty) and clears the title, unless only its fragment changed: that is
    /// the same document (a page moving its `#anchor` as it scrolls), whose title Chromium never sends again. So is
    /// another address of the same issue, which Linear and Jira switch to in place (#1618). A title (`title` set) is for the URL the tab shows; one naming another URL
    /// is stale (sent before a newer commit landed) and changes nothing, so it never moves the tab back.
    static func update(_ params: Update, in session: Session) throws -> Session {
        try validate(url: params.url, allowEmpty: false)
        guard var tabs = session.browserTabs, let index = tabs.firstIndex(where: { $0.id == params.tabID }) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(params.tabID)")
        }
        if params.title != nil, tabs[index].url != params.url { return session }
        // A commit to another origin drops the old site's favicon (#398) until the host reports the new page's.
        if params.title == nil, origin(of: params.url) != origin(of: tabs[index].url) { tabs[index].favicon = nil }
        let sameDocument = params.title == nil && (withoutFragment(params.url) == withoutFragment(tabs[index].url)
            || WorkItemRecognizer.item(for: params.url).map { WorkItemRecognizer.item(for: tabs[index].url)?.isSameItem(as: $0) == true } ?? false)
        tabs[index].url = params.url
        if !sameDocument { tabs[index].title = cleanTitle(params.title) }
        var result = session
        result.browserTabs = tabs
        return result
    }

    /// The tab with the host's favicon report (#398) for `pageURL` (nil clears). A report for a page of another origin
    /// than the tab's URL is stale (the tab moved on) and changes nothing; same origin is the same site's icon. Unknown
    /// tab `notFound`; a favicon `BrowserFavicon.isValid` refuses `invalidRequest`.
    static func setFavicon(_ favicon: Data?, pageURL: String, of tabID: BrowserTabID, in session: Session) throws -> Session {
        if let favicon, !BrowserFavicon.isValid(favicon) {
            throw ProtocolError(code: .invalidRequest, message: "A browser favicon must be a PNG of at most \(BrowserFavicon.maxBytes) bytes")
        }
        guard var tabs = session.browserTabs, let index = tabs.firstIndex(where: { $0.id == tabID }) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(tabID)")
        }
        guard let reported = origin(of: pageURL), reported == origin(of: tabs[index].url), tabs[index].favicon != favicon else { return session }
        tabs[index].favicon = favicon
        var result = session
        result.browserTabs = tabs
        return result
    }

    /// Lowercased scheme, host and effective port of an http(s) URL; nil for anything else.
    static func origin(of url: String) -> String? {
        guard let parsed = URLComponents(string: url), let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parsed.host?.lowercased(), !host.isEmpty else { return nil }
        return "\(scheme)://\(host):\(parsed.port ?? (scheme == "https" ? 443 : 80))"
    }

    /// The tab with its appearance override set (nil clears). Unknown tab `notFound`; the same value returns `session`
    /// unchanged.
    static func setAppearance(_ appearance: BrowserAppearance?, of tabID: BrowserTabID, in session: Session) throws -> Session {
        guard var tabs = session.browserTabs, let index = tabs.firstIndex(where: { $0.id == tabID }) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(tabID)")
        }
        guard tabs[index].appearance != appearance else { return session }
        tabs[index].appearance = appearance
        var result = session
        result.browserTabs = tabs
        return result
    }

    /// The tab kept from sleeping, or not (#1666; stored nil). Unknown tab `notFound`; the same value returns `session` unchanged.
    static func setKeepAwake(_ keepAwake: Bool, of tabID: BrowserTabID, in session: Session) throws -> Session {
        guard var tabs = session.browserTabs, let index = tabs.firstIndex(where: { $0.id == tabID }) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(tabID)")
        }
        guard (tabs[index].keepAwake ?? false) != keepAwake else { return session }
        tabs[index].keepAwake = keepAwake ? true : nil
        var result = session
        result.browserTabs = tabs
        return result
    }

    /// The tab held by the person, or handed back (#1680; stored nil). Taking it ends the agent's driving in the same write.
    /// Unknown tab `notFound`; the same value returns `session` unchanged.
    static func setHeld(_ held: Bool, of tabID: BrowserTabID, in session: Session) throws -> Session {
        guard var tabs = session.browserTabs, let index = tabs.firstIndex(where: { $0.id == tabID }) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(tabID)")
        }
        guard (tabs[index].held ?? false) != held else { return session }
        tabs[index].held = held ? true : nil
        if held { (tabs[index].agentActive, tabs[index].driver) = (false, nil) }
        var result = session
        result.browserTabs = tabs
        return result
    }

    /// `browserHeld` when `ops` would close a tab the person holds (#1680): it would end the hold.
    static func refuseClosingHeld(by ops: [LayoutOp], from session: Session, layout: SessionLayout) throws {
        let kept = Set((removingClosed(by: ops, from: session, layout: layout) ?? []).map(\.id))
        guard let tab = session.browserTabs?.first(where: { $0.held == true && !kept.contains($0.id) }) else { return }
        throw ProtocolError(code: .browserHeld, message: "The person holds browser tab \(tab.id): only they can close it. Leave it open.")
    }

    /// `invalidRequest` when `ops` would close a tab with unsent notes (#1644): the person's words go with the tab.
    static func refuseClosingNotes(by ops: [LayoutOp], from session: Session, layout: SessionLayout) throws {
        let kept = Set((removingClosed(by: ops, from: session, layout: layout) ?? []).map(\.id))
        guard let tab = session.browserTabs?.first(where: { $0.noteCount != nil && !kept.contains($0.id) }) else { return }
        throw ProtocolError(
            code: .invalidRequest,
            message: "Browser tab \(tab.id) holds \(tab.noteCount ?? 0) notes the person hasn't sent: only they can close it. Leave it open.")
    }

    /// The tabs left after `ops`: one a `closeTab` closed is removed unless the batch's resulting `layout` shows it
    /// again. Nil when none is left.
    static func removingClosed(by ops: [LayoutOp], from session: Session, layout: SessionLayout) -> [BrowserTab]? {
        let closed = Set(ops.compactMap { op -> BrowserTabID? in
            if case .closeTab(.browser(let id)) = op { return id }
            return nil
        })
        guard !closed.isEmpty, let tabs = session.browserTabs else { return session.browserTabs }
        let kept = tabs.filter { !closed.contains($0.id) || layout.region(of: .browser($0.id)) != nil }
        return kept.isEmpty ? nil : kept
    }
}
