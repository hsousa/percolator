import PercolatorProtocol

/// Sleeping browser tabs (#1666, ADR 0070).
extension StateStore {
    /// `browser.setKeepAwake`: one save and one `session.upserted` when it changed. Unknown tab `notFound`; archived session
    /// `invalidRequest`.
    @discardableResult
    func setBrowserKeepAwake(_ params: BrowserSetKeepAwakeParams) throws -> Session {
        guard let current = session(containingBrowserTab: params.tabID) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(params.tabID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let tabs = try BrowserTabs.setKeepAwake(params.keepAwake, of: params.tabID, in: current).browserTabs
        return try updateSession(current.id) { $0.browserTabs = tabs }
    }
}
