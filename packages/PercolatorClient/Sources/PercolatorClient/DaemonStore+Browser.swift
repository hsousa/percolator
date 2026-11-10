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

    /// Browser host tab requests (#319). Plain requests: state comes back as `browser.tabState` / `session.upserted`.
    public func navigateBrowser(_ tab: BrowserTabID, to url: String) async throws {
        try await sendAccepted(.browserNavigate(BrowserNavigateParams(tabID: tab, url: url)), tab: tab)
    }

    public func browserBack(_ tab: BrowserTabID) async throws {
        try await sendAccepted(.browserBack(BrowserTabTarget(tabID: tab)), tab: tab)
    }

    public func browserForward(_ tab: BrowserTabID) async throws {
        try await sendAccepted(.browserForward(BrowserTabTarget(tabID: tab)), tab: tab)
    }

    public func browserReload(_ tab: BrowserTabID) async throws {
        try await sendAccepted(.browserReload(BrowserTabTarget(tabID: tab)), tab: tab)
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

    /// `browser.viewer.attach` (#344): this connection shows `tab` (its native UI comes here) or stops showing it.
    public func setBrowserViewer(_ tab: BrowserTabID, attached: Bool) async throws {
        try await sendAccepted(.browserViewerAttach(BrowserViewerAttachParams(tabID: tab, attached: attached)), tab: tab)
    }

    /// `browser.native.answer` (#344): the answer to the tab's open native request.
    public func answerBrowserNative(_ params: BrowserNativeAnswerParams) async throws {
        try await sendAccepted(.browserNativeAnswer(params), tab: params.tabID)
    }

    /// `browser.viewer` (#323) for `tab`: cursor, caret, unhandled command-keys, newest 64 buffered. Ends when its consumer
    /// stops iterating (the entry is then dropped). Carries no state: nothing is replayed on reconnect.
    public func browserViewerEvents(for tab: BrowserTabID) -> AsyncStream<BrowserViewerKind> {
        let (stream, continuation) = AsyncStream.makeStream(of: BrowserViewerKind.self, bufferingPolicy: .bufferingNewest(64))
        let id = UUID()
        browserViewerStreams[tab, default: [:]][id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.dropBrowserViewer(tab, id) }
        }
        return stream
    }

    /// Test seam: live viewer streams over every tab.
    var browserViewerStreamCount: Int { browserViewerStreams.values.reduce(0) { $0 + $1.count } }

    func deliverBrowserViewer(_ event: BrowserViewerEvent) {
        for continuation in (browserViewerStreams[event.tabID] ?? [:]).values { continuation.yield(event.kind) }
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

    /// The daemon admits a remote connection's `browser.*` only under the session's topic (#319): held for the request
    /// (counted: no `sub`/`unsub` while another hold has it; local stores send none), released on every exit.
    private func sendBrowser(_ request: Request, session: SessionID?) async throws -> Response {
        guard let session else { return try await send(request) }
        await followSession(session)
        do {
            let response = try await send(request)
            await unfollowSession(session)
            return response
        } catch {
            await unfollowSession(session)
            throw error
        }
    }
}
