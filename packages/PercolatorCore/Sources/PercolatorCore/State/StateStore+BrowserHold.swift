import PercolatorProtocol

/// Who has a browser tab: the agent driving it (#1679), or the person holding it (#1680).
extension StateStore {
    /// An agent acted on the tab (#319): it is `agentActive`, and `driver` drives it while its turn lasts (#1679; an action
    /// that finishes after the turn names nobody, and leaves another agent's driving alone). Nothing while the person holds
    /// the tab (#1680): the agent only read it.
    func setBrowserDriven(_ id: BrowserTabID, by driver: BrowserDriver) {
        let session = session(containingBrowserTab: id)
        guard session?.browserTabs?.first(where: { $0.id == id })?.held != true else { return }
        let drives = session?.hasTurn(of: driver) == true
        setBrowserLive(id) {
            $0.agentActive = true
            if drives { $0.driver = driver }
        }
    }

    /// `browser.setHeld`: one save and one `session.upserted` when it changed. Unknown tab `notFound`; archived session
    /// `invalidRequest`.
    func setBrowserHeld(_ params: BrowserSetHeldParams) throws {
        guard let current = session(containingBrowserTab: params.tabID) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(params.tabID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let tabs = try BrowserTabs.setHeld(params.held, of: params.tabID, in: current).browserTabs
        try updateSession(current.id) { $0.browserTabs = tabs }
    }
}
