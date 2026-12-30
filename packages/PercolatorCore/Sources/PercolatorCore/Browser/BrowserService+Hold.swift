import PercolatorProtocol

/// The person holds a tab (#1680, `BrowserTab.held`): agents read it, nothing they send acts on it, until it is handed back.
/// `perform` enforces it.
extension BrowserService {
    static let held = ProtocolError(code: .browserHeld, message: """
        The person has taken this browser tab, so nothing was sent: you can't act on the page until they hand it back. You can \
        still read it (browser_snapshot, browser_screenshot, browser_wait_for). If you need it, ask them to click Hand Back.
        """)

    /// `browser.setHeld`. After a hand-back the page may have changed: the agent's next op fails `browserTaken` once.
    func setHeld(_ params: BrowserSetHeldParams) async throws {
        guard !stopped else { throw Self.unavailable }
        let id = params.tabID
        let was = try await liveTab(id).tab.held == true
        // Counted before the write and after it: an op that found the tab free then sends nothing, whenever it did.
        if params.held { countHold(id) }
        try await store.setBrowserHeld(params)
        if params.held {
            countHold(id)
            // The refusals say it all.
            takenOver.remove(id)
        } else if was {
            takenOver.insert(id)
        }
    }

    private func countHold(_ id: BrowserTabID) {
        nextHold += 1
        holds[id] = nextHold
    }
}
