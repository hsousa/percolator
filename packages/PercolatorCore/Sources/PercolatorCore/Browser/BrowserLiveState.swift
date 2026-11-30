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
    /// The open inspector (#416).
    var inspector: BrowserInspector?

    static let none = BrowserLiveState()
}

extension BrowserTab {
    var live: BrowserLiveState {
        get {
            BrowserLiveState(
                loading: loading, canGoBack: canGoBack, canGoForward: canGoForward, contextID: contextID,
                viewport: viewport, agentActive: agentActive, inspector: inspector
            )
        }
        set {
            loading = newValue.loading
            canGoBack = newValue.canGoBack
            canGoForward = newValue.canGoForward
            contextID = newValue.contextID
            viewport = newValue.viewport
            agentActive = newValue.agentActive
            inspector = newValue.inspector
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
    /// The session as a remote or tool connection sees it: no tab's `contextID`.
    var withoutBrowserContext: Session {
        guard browserTabs?.contains(where: \.hasContext) == true else { return self }
        var session = self
        session.browserTabs = browserTabs?.map(\.withoutContext)
        return session
    }
}
