import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `panel.view` events (#1416, ADR 0050): a panel tab's tree, run state and last failure, full replacement, newest wins
    /// per tab. Not part of the mirror (trees can be large and only a shown tab needs one): a panel model reads the current
    /// view with `panelView(session:tab:)` and follows this stream (`EventFanOut`, newest 64 buffered) while it is shown.
    public func panelViews() -> AsyncStream<PanelView> { panelViewFanOut.stream() }

    /// Test seam: live `panelViews()` streams.
    var panelViewStreamCount: Int { panelViewFanOut.count }

    /// `panel.open`: a tab of `panel` with `props` in `session` (the session's tab already on that panel with the same
    /// props, if any), in `region` (nil: `SessionLayout.openingRegion`'s choice). The tab arrives with `session.upserted`.
    public func openPanel(session: SessionID, panel: String, props: [String: JSONValue]? = nil, region: LayoutRegion? = nil) async throws -> PanelTab {
        let request = Request.panelOpen(PanelOpenParams(sessionID: session, panel: panel, props: props, region: region))
        switch try await send(request, holdingTopicOf: session) {
        case .panelTab(let tab): return tab
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.list`: the panels `session` can open, by name (#1428: the palette's Open… and the tab bar's +).
    public func listPanels(session: SessionID) async throws -> [PanelInfo] {
        switch try await send(.panelList(PanelListParams(sessionID: session)), holdingTopicOf: session) {
        case .panels(let panels): return panels
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.view`: the tab's current view.
    public func panelView(session: SessionID, tab: PanelTabID) async throws -> PanelView {
        switch try await send(.panelView(PanelTabTarget(sessionID: session, tabID: tab)), holdingTopicOf: session) {
        case .panelView(let view): return view
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.setState`: the tab's toolbar values; the stored tab arrives with `session.upserted`.
    public func setPanelState(session: SessionID, tab: PanelTabID, state: [String: JSONValue]) async throws {
        try await sendAccepted(.panelSetState(PanelSetStateParams(sessionID: session, tabID: tab, state: state)), session: session)
    }

    /// `panel.setColumns` (#1567): the person's columns of one table; nil = as the program declares them. The stored tab arrives
    /// with `session.upserted`.
    public func setPanelColumns(session: SessionID, tab: PanelTabID, table: String, columns: PanelTableColumns?) async throws {
        let params = PanelSetColumnsParams(sessionID: session, tabID: tab, table: table, columns: columns)
        try await sendAccepted(.panelSetColumns(params), session: session)
    }

    /// `panel.act`: what the person did in the tab, answered once the click's work is done (#1424) with what only this
    /// client can do. `key`: what the click's progress shows on (`PanelView.acts`). Only ever from the person's own click
    /// or tap (ADR 0050).
    @discardableResult
    public func actInPanel(session: SessionID, tab: PanelTabID, input: PanelUserInput, key: String? = nil) async throws -> PanelActed {
        switch try await send(.panelAct(PanelActParams(sessionID: session, tabID: tab, input: input, key: key)), holdingTopicOf: session) {
        case .panelActed(let acted): return acted
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.trust` (#1417): the person approves the session's project panel `panel` at `hash`, the hash its view's
    /// `approval` showed; the tab reruns and its view arrives as a `panel.view` event. `panelUntrusted`: the folder changed
    /// since, show the new approval. Only ever from the person's own click or tap.
    public func trustPanel(session: SessionID, panel: String, hash: String) async throws {
        try await sendAccepted(.panelTrust(PanelTrustParams(sessionID: session, panel: panel, hash: hash)), session: session)
    }

    /// `panel.catalog` (#1429): Settings > Panels' list of one scope, nothing run: nil = this host's bundled and host
    /// panels, else `project`'s own (its root checkout's). Plain request; `unsupported` before 213.
    public func panelCatalog(project: ProjectID?) async throws -> [PanelInfo] {
        switch try await send(.panelCatalog(PanelCatalogParams(projectID: project))) {
        case .panels(let panels): return panels
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.choices` (#1569): the choices `panel`'s program lists for `prop`, given the settings form's `values`: in `session`, else in
    /// `project`'s root checkout, else on the host. The program runs once; no tab changes. `unsupported` before 238.
    public func panelChoices(
        session: SessionID? = nil, project: ProjectID? = nil, panel: String, prop: String, values: [String: JSONValue], ask: PanelChoicesAsk
    ) async throws -> PanelChoices {
        let request = Request.panelChoices(PanelChoicesParams(sessionID: session, projectID: project, panel: panel, prop: prop, values: values, ask: ask))
        let response = if let session { try await send(request, holdingTopicOf: session) } else { try await send(request) }
        switch response {
        case .panelChoices(let choices): return choices
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.trust` from Settings (#1429): approves `project`'s own panel `panel` at the `hash` its catalog row showed.
    /// `panelUntrusted`: it changed since, list again. Only ever from the person's own click or tap.
    public func trustPanel(project: ProjectID, panel: String, hash: String) async throws {
        switch try await send(.panelTrust(PanelTrustParams(projectID: project, panel: panel, hash: hash))) {
        case .accepted: return
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.customize` (#1430): copies the bundled `panel` to the host, answering the copy. Its open tabs rerun. Only ever
    /// from the person's own click or tap, as the three below.
    public func customizePanel(_ panel: String) async throws -> PanelInfo {
        switch try await send(.panelCustomize(PanelBundledParams(panel: panel))) {
        case .panels(let panels):
            guard let copy = panels.first else { throw ClientError.unexpectedResponse }
            return copy
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.compare` (#1430): what changed in the bundled `panel` since the host's copy was made.
    public func comparePanel(_ panel: String) async throws -> PanelComparison {
        switch try await send(.panelCompare(PanelBundledParams(panel: panel))) {
        case .panelComparison(let comparison): return comparison
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.keepCustomized` (#1430): the bundled `panel` at `version` was seen, the copy stays.
    public func keepCustomizedPanel(_ panel: String, version: String) async throws {
        try await sendPlain(.panelKeepCustomized(PanelKeepCustomizedParams(panel: panel, version: version)))
    }

    /// `panel.resetToBundled` (#1430): the host's `panel` goes to the host's Trash and the bundled one is back.
    public func resetPanelToBundled(_ panel: String) async throws {
        try await sendPlain(.panelResetToBundled(PanelBundledParams(panel: panel)))
    }

    /// `panel.image` (#1663, ADR 0071): the image at `url` in the tab's detail, fetched by the daemon from a host the person
    /// allowed for its panel; a refusal or failure is an answer. `unsupported` before 259.
    public func panelImage(session: SessionID, tab: PanelTabID, url: String) async throws -> PanelImage {
        switch try await send(.panelImage(PanelImageParams(sessionID: session, tabID: tab, url: url)), holdingTopicOf: session) {
        case .panelImage(let image): return image
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.setImageHost` (#1663): the person allows `host`'s images in the tab's panel, or takes that back; its tabs' views
    /// arrive with the panel's hosts. Only ever from the person's own click or tap, as the one below.
    public func setPanelImageHost(session: SessionID, tab: PanelTabID, host: String, allowed: Bool) async throws {
        try await sendAccepted(.panelSetImageHost(PanelImageHostParams(sessionID: session, tabID: tab, host: host, allowed: allowed)), session: session)
    }

    /// The same from Settings, for a panel its catalog lists: `project`'s own, nil = the host's.
    public func setPanelImageHost(panel: String, project: ProjectID?, host: String, allowed: Bool) async throws {
        try await sendPlain(.panelSetImageHost(PanelImageHostParams(panel: panel, projectID: project, host: host, allowed: allowed)))
    }

    private func sendPlain(_ request: Request) async throws {
        switch try await send(request) {
        case .accepted: return
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `panel.refresh` (#1419): rerun the tab now (the panel menu's Refresh, the error banner's Retry). Only ever from the
    /// person's own click or tap.
    public func refreshPanel(session: SessionID, tab: PanelTabID) async throws {
        try await sendAccepted(.panelRefresh(PanelTabTarget(sessionID: session, tabID: tab)), session: session)
    }

    private func sendAccepted(_ request: Request, session: SessionID) async throws {
        switch try await send(request, holdingTopicOf: session) {
        case .accepted: return
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }
}
