import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// What a clicked web link (transcript, terminal) does in a window (#256), decided when it is clicked
/// over the session as the store has it then. Pure; `WorkspaceActions.openLink` carries it out.
enum LinkOpening: Equatable {
    /// The system browser (`AccountLoginFlow.opensInBrowser` already passed: never under UI tests).
    case external(URL)
    /// Select the session's browser tab, retargeting it (`browser.navigate`) to `url` first when `navigate`.
    case focus(BrowserTabID, url: URL, navigate: Bool)
    /// A new browser tab in the session (`browser.open`).
    case openNew(URL)
    case nothing

    /// `stored` is the raw `LinkOpenMode` setting (unreadable → default). A session that is gone or archived has no
    /// browser to hold the link: anything the session browser would take goes to the system browser instead.
    static func decide(url: URL, stored: String?, commandDown: Bool, session: Session?, isUITesting: Bool) -> LinkOpening {
        let live = session.flatMap { $0.status == .archived ? nil : $0 }
        let route = LinkOpenRoute.decide(
            url: url, mode: LinkOpenMode(stored: stored), commandDown: commandDown, tabs: live.map(placedTabs) ?? [])
        switch route {
        case .ignore:
            return .nothing
        case .system(let url):
            return external(url, isUITesting: isUITesting)
        case .focusExisting(let id, let navigateTo):
            return .focus(id, url: navigateTo ?? url, navigate: navigateTo != nil)
        case .openNew(let url):
            return live == nil ? external(url, isUITesting: isUITesting) : .openNew(url)
        }
    }

    /// The session's browser tabs its layout shows (a tab the layout doesn't place can't be selected).
    static func placedTabs(_ session: Session) -> [BrowserTab] {
        let layout = session.effectiveLayout
        return (session.browserTabs ?? []).filter { layout.region(of: .browser($0.id)) != nil }
    }

    /// Whether `tab` is still one of `session`'s placed tabs (it can close between the click and the step).
    static func holds(_ tab: BrowserTabID, in session: Session?) -> Bool {
        guard let session else { return false }
        return placedTabs(session).contains { $0.id == tab }
    }

    private static func external(_ url: URL, isUITesting: Bool) -> LinkOpening {
        AccountLoginFlow.opensInBrowser(url, isUITesting: isUITesting) ? .external(url) : .nothing
    }
}

extension WorkspaceActions {
    /// Opens a clicked link of `sessionID`'s surfaces (#256): reads the session as the store has it now, decides
    /// (`LinkOpening`), then opens the system browser, selects (and retargets) the session's tab, or opens a new one.
    /// A tab that closed meanwhile gets a new tab instead; other refusals show in the window's alert.
    func openLink(
        _ url: URL, commandDown: Bool, in sessionID: SessionID, stored: String?, isUITesting: Bool,
        openExternally: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) async {
        let step = LinkOpening.decide(
            url: url, stored: stored, commandDown: commandDown, session: store.session(sessionID), isUITesting: isUITesting)
        switch step {
        case .nothing:
            return
        case .external(let url):
            openExternally(url)
        case .openNew(let url):
            await openNewTab(url, in: sessionID, isUITesting: isUITesting, openExternally: openExternally)
        case .focus(let tab, let url, let navigate):
            if navigate {
                do {
                    try await store.navigateBrowser(tab, to: url.absoluteString)
                } catch {
                    if LinkOpening.holds(tab, in: store.session(sessionID)) {
                        scene.errorMessage = ErrorMessage.text(for: error)
                    } else {
                        await openNewTab(url, in: sessionID, isUITesting: isUITesting, openExternally: openExternally)
                    }
                    return
                }
            }
            guard let session = store.session(sessionID), LinkOpening.holds(tab, in: session) else {
                await openNewTab(url, in: sessionID, isUITesting: isUITesting, openExternally: openExternally)
                return
            }
            await show(.browser(tab), in: session)
        }
    }

    /// A new tab in the session as it is now; a session gone meanwhile sends the link to the system browser.
    private func openNewTab(
        _ url: URL, in sessionID: SessionID, isUITesting: Bool, openExternally: @MainActor (URL) -> Void
    ) async {
        guard let session = store.session(sessionID), session.status != .archived else {
            if AccountLoginFlow.opensInBrowser(url, isUITesting: isUITesting) { openExternally(url) }
            return
        }
        await openBrowser(url: url.absoluteString, in: session)
    }
}

extension HostScope {
    /// What a link click in `sessionID`'s surfaces runs (terminal, transcript via `linkPreviewer`; never the limit
    /// banner's Get more usage, which always opens the system browser): the session and the setting
    /// (`LinkOpenMode.storageKey` in `defaults`) are read when clicked; `commandDown` is the caller's (the terminal
    /// always passes false: ⌘-click is its activation gesture).
    func linkOpener(
        scene: SceneModel, session sessionID: SessionID, defaults: UserDefaults = .standard
    ) -> @MainActor (URL, _ commandDown: Bool) -> Void {
        { [weak scene, store, isUITesting] url, commandDown in
            guard let scene else { return }
            let stored = defaults.string(forKey: LinkOpenMode.storageKey)
            Task {
                await WorkspaceActions(store: store, scene: scene).openLink(
                    url, commandDown: commandDown, in: sessionID, stored: stored, isUITesting: isUITesting)
            }
        }
    }

    /// A transcript's file handling for one agent surface of `sessionID` (#477): a file link or Open in sidebar opens the
    /// file's preview tab (`WorkspaceActions.openPreview`, refusals in the window's alert; the session as the store has it
    /// when clicked), pictures are read through the daemon, thumbnails cached host-wide. The surface keeps it for its
    /// lifetime (the transcript compares it by identity).
    func transcriptFiles(scene: SceneModel, session sessionID: SessionID) -> TranscriptFiles {
        TranscriptFiles(
            session: sessionID, thumbnails: transcriptThumbnails,
            open: { [weak scene, store] path in
                guard let scene else { return }
                Task {
                    guard let current = store.session(sessionID) else { return }
                    await WorkspaceActions(store: store, scene: scene).openPreview(path: path, in: current)
                }
            },
            read: { [store] path in try await store.readImageBytes(session: sessionID, path: path) },
            quarantine: { [connection] in FileQuarantine.for(connection) },
            openLocal: Self.localFileOpener(isLocal: ref == .local, scene: scene)
        )
    }

    /// A `file:` link outside the transcript rules (#521): This Mac's go through `LocalFileLink` (refusals in the window's
    /// alert); a remote host's path isn't on this Mac, so it has none.
    static func localFileOpener(
        isLocal: Bool, scene: SceneModel, link: LocalFileLink = LocalFileLink()
    ) -> (@MainActor (URL) -> Void)? {
        guard isLocal else { return nil }
        return { [weak scene] url in
            Task { await link.open(url) { scene?.errorMessage = $0 } }
        }
    }

    /// A transcript's link previewer for one agent surface of `sessionID`: the host's previews, opening through
    /// `linkOpener`. The surface keeps it for its lifetime (the transcript compares it by identity).
    func linkPreviewer(scene: SceneModel, session sessionID: SessionID) -> LinkPreviewer {
        let previews = linkPreviews
        return LinkPreviewer(
            hostName: self.previewHostName,
            lookup: { url in await previews.outcome(for: url) },
            cached: { url in previews.cached(url) },
            open: linkOpener(scene: scene, session: sessionID)
        )
    }
}
