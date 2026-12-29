import PercolatorProtocol

/// A browser tab's live fields (#319): what the browser host reports, held on the store's in-memory tabs only.
/// `StateStore.save` strips them (like `Session.git`); `StateStore.setBrowserLive` is their only writer.
struct BrowserLiveState: Hashable, Sendable {
    var loading: Bool?
    var canGoBack: Bool?
    var canGoForward: Bool?
    var contextID: UInt32?
    var viewport: BrowserViewport?
    var agentActive: Bool?
    /// The agent driving now (#1679): set and ended with a turn by `StateStore`, never by hand.
    var driver: BrowserDriver?
    /// The open inspector (#416).
    var inspector: BrowserInspector?
    /// Unloaded while hidden (#1666, `BrowserService+Sleep`).
    var asleep: Bool?

    static let none = BrowserLiveState()

    /// This tab once its page sleeps: Back and Forward still say what they can do, its size is kept for the wake, and
    /// who drives it for the takeover (the agent hears `browserTaken` though the person took a woken page).
    func asleep(on page: BrowserPageHistory) -> BrowserLiveState {
        BrowserLiveState(canGoBack: page.hasBack, canGoForward: page.hasForward, viewport: viewport, agentActive: agentActive, driver: driver, asleep: true)
    }
}

extension BrowserTab {
    var live: BrowserLiveState {
        get {
            BrowserLiveState(
                loading: loading, canGoBack: canGoBack, canGoForward: canGoForward, contextID: contextID,
                viewport: viewport, agentActive: agentActive, driver: driver, inspector: inspector, asleep: asleep
            )
        }
        set {
            loading = newValue.loading
            canGoBack = newValue.canGoBack
            canGoForward = newValue.canGoForward
            contextID = newValue.contextID
            viewport = newValue.viewport
            agentActive = newValue.agentActive
            driver = newValue.driver
            inspector = newValue.inspector
            asleep = newValue.asleep
        }
    }

    /// What the session row holds.
    var withoutLive: BrowserTab {
        var tab = self
        tab.live = .none
        return tab
    }

    /// What a remote or tool connection sees: `contextID` (the page's and the inspector's) names a layer context on this Mac.
    var withoutContext: BrowserTab {
        var tab = self
        tab.contextID = nil
        tab.inspector?.contextID = nil
        return tab
    }

    var hasContext: Bool { contextID != nil || inspector?.contextID != nil }
}

extension Session {
    /// The driver's turn runs (or waits on the person); an unnamed driver's, any agent's (#1679).
    func hasTurn(of driver: BrowserDriver) -> Bool {
        agents.contains { $0.turn != nil && (driver.agentID == nil || driver.agentID == $0.id) }
    }

    /// No tab names a driver whose turn is over (#1679); part of every session update, so the two reach clients together.
    mutating func endBrowserDriving() {
        guard let tabs = browserTabs else { return }
        for index in tabs.indices {
            if let driver = tabs[index].driver, !hasTurn(of: driver) { browserTabs?[index].driver = nil }
        }
    }

    /// The session as a remote or tool connection sees it: no tab's `contextID`.
    var withoutBrowserContext: Session {
        guard browserTabs?.contains(where: \.hasContext) == true else { return self }
        var session = self
        session.browserTabs = browserTabs?.map(\.withoutContext)
        return session
    }
}
