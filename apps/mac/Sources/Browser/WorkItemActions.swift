import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What a browser tab does with the issue on its page or behind a link (#1617, ADR 0066): the ONE home of the toolbar's
/// button, the section in the page (#1707), the ⋯ menu, the app commands and the link menu. `session` = the tab's; everything resolves on its host.
@MainActor struct WorkItemActions {
    let store: DaemonStore
    let previews: LinkPreviewCache?
    let scene: SceneModel
    let session: SessionID

    init(host: HostScope, scene: SceneModel, session: SessionID) {
        self.init(store: host.store, previews: host.linkPreviews, scene: scene, session: session)
    }

    init(store: DaemonStore, previews: LinkPreviewCache?, scene: SceneModel, session: SessionID) {
        self.store = store
        self.previews = previews
        self.scene = scene
        self.session = session
    }

    /// `store` = the tab's host's: its projects say which hosts run Forejo (read only for such an address).
    static func item(of tab: BrowserTab?, in store: DaemonStore) -> WorkItem? {
        tab.flatMap { WorkItemRecognizer.item(for: $0.url, projects: store.projects) }
    }

    /// Reads the host's sessions only for an issue: other pages never wake on them.
    func offer(for item: WorkItem?) -> WorkItemOffer? {
        guard let item, let own = store.session(session) else { return nil }
        return WorkItemOffer(item, in: own, among: store.sessions)
    }

    /// Shows the issue's session, or opens New Session on it once its title is known (`WorkItemStarter`).
    func open(_ item: WorkItem) {
        switch offer(for: item) {
        case .show(_, let id): scene.selectedSessionID = id
        case .start(let item): start(item)
        case nil: return
        }
    }

    private func start(_ item: WorkItem) {
        guard let previews, let own = store.session(session) else { return }
        let tab = own.id, project = own.projectID
        scene.workItemStarter.start(item, pageTitle: WorkItemStarter.pageTitle(of: item, in: own), previews: previews) { [weak scene, store] title in
            // The person moved on while the title was looked up: nothing opens over what they do now.
            guard let scene, scene.sessionIDOnScreen(in: store) == tab, !scene.hasOtherPresentation else { return }
            scene.requestNewSession(on: item, title: title, tabProject: project)
        }
    }

    /// New Session on an issue a link named (#1709), on the host that has its repository's project.
    static func start(_ item: WorkItem, fromLinkIn scene: SceneModel, app: AppModel) {
        guard let ref = app.hosts.startHost(for: item, window: scene.selectedHost), let host = app.scope(for: ref) else {
            scene.errorMessage = String(localized: "Percolator can’t start a session on \(item.reference): no host is connected.")
            return
        }
        scene.selectHost(ref)
        let session = scene.selectedSessionID, project = scene.selectedProjectID
        scene.workItemStarter.start(item, pageTitle: nil, previews: host.linkPreviews) { [weak scene] title in
            // The person moved on while the title was looked up: nothing opens over what they do now.
            guard let scene, scene.selectedHost == ref, scene.selectedSessionID == session, scene.selectedProjectID == project,
                  !scene.hasOtherPresentation else { return }
            scene.requestNewSession(on: item, title: title, tabProject: nil)
        }
    }

    /// The agent whose message field takes a reference; nil: the session has none open.
    var referenceAgent: AgentID? { store.session(session)?.defaultAgent?.id }

    /// Adds the issue's reference to the end of the session's message field, unsent, and shows that agent.
    func insertReference(to item: WorkItem) async {
        guard let agent = referenceAgent else { return }
        scene.seedDraft(WorkItemReference.appended(item, to: scene.composerText(for: agent)), for: agent)
        await WorkspaceActions(store: store, scene: scene).revealAgent(agent, in: session)
    }

    /// The link menu's rows for `link`: none for a link that is no issue's.
    func linkItems(for link: String) -> [BrowserLinkMenuItem] {
        guard let item = WorkItemRecognizer.item(for: link, projects: store.projects) else { return [] }
        var items: [BrowserLinkMenuItem] = []
        if let offer = offer(for: item) {
            items.append(BrowserLinkMenuItem(id: "browser-link-start-session", title: offer.menuTitle) { open(item) })
        }
        if referenceAgent != nil {
            items.append(BrowserLinkMenuItem(id: "browser-link-insert-reference", title: WorkItemReference.menuTitle(for: item)) {
                Task { await insertReference(to: item) }
            })
        }
        return items
    }
}

/// A row this app adds to a page's link menu; the page never hears of it.
struct BrowserLinkMenuItem {
    let id: String
    let title: String
    let perform: @MainActor () -> Void
}

/// The Start Session / Show Session icon beside the address of a recognised issue. A leaf view: only it reads the host's sessions.
struct WorkItemButton: View {
    let tab: BrowserTab?
    let session: SessionID
    let scene: SceneModel
    let host: HostScope
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The offer on screen: follows the live one in an animated update, so the address field moves with it.
    @State private var shown: WorkItemOffer?

    private var actions: WorkItemActions { WorkItemActions(host: host, scene: scene, session: session) }

    var body: some View {
        let offer = actions.offer(for: WorkItemActions.item(of: tab, in: host.store))
        HStack(spacing: 0) {
            if let shown { button(shown).transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.9))) }
        }
        .onAppear { shown = offer }
        .task(id: offer) {
            if case .start(let item)? = offer { await scene.workItemStarter.prepare(item, previews: host.linkPreviews) }
        }
        .onChange(of: offer) { _, offer in withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { shown = offer } }
    }

    private func button(_ offer: WorkItemOffer) -> some View {
        let loading = scene.workItemStarter.pending?.isSameItem(as: offer.item) == true
        return Button { actions.open(offer.item) } label: {
            // The spinner sits over the hidden symbol: the button keeps its size.
            Image(systemName: offer.symbol)
                .opacity(loading ? 0 : 1)
                .overlay { if loading { ProgressView().controlSize(.mini) } }
        }
        .font(BarSymbol.font)
        .disabled(loading)
        .help(offer.menuTitle)
        .accessibilityLabel(offer.title)
        .accessibilityIdentifier("browser-work-item")
        .padding(.leading, Spacing.s)
    }
}
