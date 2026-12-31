import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// The current connection as a browser media source (#317; nil without a connection).
    public var browserMediaSource: (any BrowserMediaSource)? { client }

    /// `browser.open` (#255): a new tab (`url` empty) or the session's tab already on `url`, in `region` (nil: the
    /// daemon's default, side). Plain request: the tab arrives with the session's event; the answer is its id.
    public func openBrowser(session: SessionID, url: String, region: LayoutRegion?) async throws -> BrowserTabID {
        let response = try await sendBrowser(.browserOpen(BrowserOpenParams(sessionID: session, url: url, region: region)), session: session)
        guard case .browserTab(let id) = response else { throw ClientError.unexpectedResponse }
        return id
    }

    /// `browser.setAppearance` (v79): the tab page's light/dark override (nil = follow the system). Plain request: the
    /// stored value comes back with the session's `session.upserted`.
    public func setBrowserAppearance(tab: BrowserTabID, appearance: BrowserAppearance?) async throws {
        try await sendAccepted(.browserSetAppearance(BrowserSetAppearanceParams(tabID: tab, appearance: appearance)), tab: tab)
    }

    /// Whether the connected daemon puts hidden tabs to sleep (#1666): UI hides Keep Awake otherwise.
    public var supportsBrowserSleep: Bool { supports(method: "browser.setKeepAwake") }

    /// `browser.setKeepAwake` (#1666): the tab never sleeps while on; comes back as `BrowserTab.keepAwake`.
    public func setBrowserKeepAwake(tab: BrowserTabID, keepAwake: Bool) async throws {
        try await sendAccepted(.browserSetKeepAwake(BrowserSetKeepAwakeParams(tabID: tab, keepAwake: keepAwake)), tab: tab)
    }

    /// `browser.sleepPicture` (#1666): the last view of a sleeping tab, nil when the daemon has none. Never wakes it.
    public func browserSleepPicture(of tab: BrowserTabID) async throws -> Data? {
        let response = try await sendBrowser(.browserSleepPicture(BrowserTabTarget(tabID: tab)), session: browserSession(of: tab))
        guard case .browserSleepPicture(let picture) = response else { throw ClientError.unexpectedResponse }
        return picture.data
    }

    /// Browser host tab requests (#319). Plain requests: state comes back as `browser.tabState` / `session.upserted`.
    public func navigateBrowser(_ tab: BrowserTabID, to url: String) async throws {
        try await sendAccepted(.browserNavigate(BrowserNavigateParams(tabID: tab, url: url)), tab: tab)
    }

    /// `browser.navigate` `path` (#931): a local file on the tab's host (absolute or `~/`), opened as its `file://` page.
    public func navigateBrowser(_ tab: BrowserTabID, toPath path: String) async throws {
        try await sendAccepted(.browserNavigate(BrowserNavigateParams(tabID: tab, url: "", path: path)), tab: tab)
    }

    public func browserBack(_ tab: BrowserTabID) async throws {
        try await sendAccepted(.browserBack(BrowserTabTarget(tabID: tab)), tab: tab)
    }

    public func browserForward(_ tab: BrowserTabID) async throws {
        try await sendAccepted(.browserForward(BrowserTabTarget(tabID: tab)), tab: tab)
    }

    /// `ignoringCache`: an older daemon reloads as usual.
    public func browserReload(_ tab: BrowserTabID, ignoringCache: Bool = false) async throws {
        try await sendAccepted(.browserReload(BrowserTabTarget(tabID: tab, ignoringCache: ignoringCache ? true : nil)), tab: tab)
    }

    /// Whether the connected daemon finds text in a page: UI hides Find in Page otherwise.
    public var supportsBrowserFind: Bool { supports(method: "browser.find") }

    /// `browser.find`: the matches of `text` in the tab's page, one of them selected; the same text again steps on, "" ends
    /// the search.
    public func findInBrowser(_ tab: BrowserTabID, text: String, back: Bool = false) async throws -> BrowserFound {
        let params = BrowserFindParams(tabID: tab, text: text, back: back ? true : nil)
        let response = try await sendBrowser(.browserFind(params), session: browserSession(of: tab))
        guard case .browserFound(let found) = response else { throw ClientError.unexpectedResponse }
        return found
    }

    /// The viewport the host applied (it rounds the size).
    public func setBrowserGeometry(_ params: BrowserGeometryParams) async throws -> BrowserViewport {
        let response = try await sendBrowser(.browserGeometry(params), session: browserSession(of: params.tabID))
        guard case .browserViewport(let viewport) = response else { throw ClientError.unexpectedResponse }
        return viewport
    }

    public func sendBrowserInput(_ params: BrowserInputParams) async throws {
        try await sendAccepted(.browserInput(params), tab: params.tabID)
    }

    public func zoomBrowser(_ params: BrowserZoomParams) async throws {
        try await sendAccepted(.browserZoom(params), tab: params.tabID)
    }

    /// The person takes the tab over from an agent (`browserTaken` for its next call).
    public func takeBrowserControl(_ tab: BrowserTabID) async throws {
        try await sendAccepted(.browserControl(BrowserTabTarget(tabID: tab)), tab: tab)
    }

    /// Whether the connected daemon lets the person hold a tab (#1680): UI hides Take Over otherwise.
    public var supportsBrowserHold: Bool { supports(method: "browser.setHeld") }

    /// `browser.setHeld` (#1680): keeps agents from acting on the tab until it is handed back; comes back as `BrowserTab.held`.
    public func setBrowserHeld(_ tab: BrowserTabID, held: Bool) async throws {
        try await sendAccepted(.browserSetHeld(BrowserSetHeldParams(tabID: tab, held: held)), tab: tab)
    }

    /// `browser.viewer.attach` (#344): this connection shows `tab` (its native UI comes here) or stops showing it.
    /// `surface` (#417): `.inspector` places the inspector surface only (it has no native UI); nil = the page.
    public func setBrowserViewer(_ tab: BrowserTabID, attached: Bool, surface: BrowserSurface? = nil) async throws {
        try await sendAccepted(.browserViewerAttach(BrowserViewerAttachParams(tabID: tab, attached: attached, surface: surface)), tab: tab)
    }

    /// `browser.inspector.open` (#416/#417): the person's DevTools inspector of `tab` (idempotent). Plain request: the
    /// open inspector arrives as `BrowserTab.inspector`.
    public func openBrowserInspector(_ tab: BrowserTabID) async throws {
        try await sendAccepted(.browserInspectorOpen(BrowserTabTarget(tabID: tab)), tab: tab)
    }

    /// `browser.inspector.close`: `BrowserTab.inspector` goes nil with the tab's next state.
    public func closeBrowserInspector(_ tab: BrowserTabID) async throws {
        try await sendAccepted(.browserInspectorClose(BrowserTabTarget(tabID: tab)), tab: tab)
    }

    /// `browser.native.answer` (#344): the answer to the tab's open native request.
    public func answerBrowserNative(_ params: BrowserNativeAnswerParams) async throws {
        try await sendAccepted(.browserNativeAnswer(params), tab: params.tabID)
    }

    /// `browser.viewer` (#323) for `tab`'s `surface` (#417; an event without one is the page's): cursor, caret, unhandled
    /// command-keys, newest 64 buffered. Ends when its consumer
    /// stops iterating (the entry is then dropped). Carries no state: nothing is replayed on reconnect.
    public func browserViewerEvents(for tab: BrowserTabID, surface: BrowserSurface = .page) -> AsyncStream<BrowserViewerKind> {
        let (stream, continuation) = AsyncStream.makeStream(of: BrowserViewerKind.self, bufferingPolicy: .bufferingNewest(64))
        let id = UUID()
        browserViewerStreams[tab, default: [:]][id] = BrowserViewerStream(surface: surface, continuation: continuation)
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.dropBrowserViewer(tab, id) }
        }
        return stream
    }

    /// `browser.agentPointer` (#1682) for `tab`: where an agent acts on its page, for `BrowserAgentCursor`. Nothing is replayed.
    public func browserAgentPointers(for tab: BrowserTabID) -> AsyncStream<BrowserAgentPointer> { browserPointerStreams.stream(for: tab) }

    /// `browser.sectionAction` (#1707) for `tab`: this device's person clicked in Percolator's section of its page. Nothing is
    /// replayed; every window showing the tab gets it (PercolatorUI `onBrowserSectionAction`).
    public func browserSectionActions(for tab: BrowserTabID) -> AsyncStream<BrowserSectionAction> { browserSectionStreams.stream(for: tab) }

    /// Test seam: live viewer streams over every tab.
    var browserViewerStreamCount: Int { browserViewerStreams.values.reduce(0) { $0 + $1.count } }

    func deliverBrowserViewer(_ event: BrowserViewerEvent) {
        let surface = event.surface ?? .page
        for stream in (browserViewerStreams[event.tabID] ?? [:]).values where stream.surface == surface {
            stream.continuation.yield(event.kind)
        }
    }

    private func dropBrowserViewer(_ tab: BrowserTabID, _ id: UUID) {
        browserViewerStreams[tab]?[id] = nil
        if browserViewerStreams[tab]?.isEmpty == true { browserViewerStreams[tab] = nil }
    }

    /// The mirrored session holding `tab` (nil: unknown here; sent without a topic, the daemon answers). Internal for tests.
    func browserSession(of tab: BrowserTabID) -> SessionID? {
        sessionsByID.values.first { $0.browserTabs?.contains { $0.id == tab } == true }?.id
    }

    private func sendAccepted(_ request: Request, tab: BrowserTabID) async throws {
        guard case .accepted = try await sendBrowser(request, session: browserSession(of: tab)) else { throw ClientError.unexpectedResponse }
    }

    /// The daemon admits a remote connection's `browser.*` only under the session's topic (#319): `send(_:holdingTopicOf:)`.
    private func sendBrowser(_ request: Request, session: SessionID?) async throws -> Response {
        try await send(request, holdingTopicOf: session)
    }
}

/// One `browserViewerEvents` consumer: the surface it follows and its stream.
struct BrowserViewerStream {
    let surface: BrowserSurface
    let continuation: AsyncStream<BrowserViewerKind>.Continuation
}
