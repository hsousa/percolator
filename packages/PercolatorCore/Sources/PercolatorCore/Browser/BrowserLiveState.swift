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

    static let none = BrowserLiveState()
}

extension BrowserTab {
    var live: BrowserLiveState {
        get {
            BrowserLiveState(
                loading: loading, canGoBack: canGoBack, canGoForward: canGoForward, contextID: contextID,
                viewport: viewport, agentActive: agentActive
            )
        }
        set {
            loading = newValue.loading
            canGoBack = newValue.canGoBack
            canGoForward = newValue.canGoForward
            contextID = newValue.contextID
            viewport = newValue.viewport
            agentActive = newValue.agentActive
        }
    }

    /// What `sessions.json` holds.
    var withoutLive: BrowserTab {
        var tab = self
        tab.live = .none
        return tab
    }

    /// What a remote or tool connection sees: `contextID` names a layer context on this Mac.
    var withoutContext: BrowserTab {
        var tab = self
        tab.contextID = nil
        return tab
    }
}

extension Session {
    /// The session as a remote or tool connection sees it: no tab's `contextID`.
    var withoutBrowserContext: Session {
        guard browserTabs?.contains(where: { $0.contextID != nil }) == true else { return self }
        var session = self
        session.browserTabs = browserTabs?.map(\.withoutContext)
        return session
    }
}
