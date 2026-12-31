import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What the browser's menu does with its page's issue in this scene (#1617): shows its session or opens New Session on it,
/// and puts its reference in the session's message field.
struct IssueSessions: Sendable {
    let open: @MainActor @Sendable (WorkItemOffer, Session) -> Void
    let insertReference: @MainActor @Sendable (WorkItem, Session) -> Void
    /// Looks up the title of an issue on screen, so `open` needn't wait for it.
    let prepare: @MainActor @Sendable (WorkItem) async -> Void
}

extension EnvironmentValues {
    @Entry var issueSessions: IssueSessions?
}

/// Prepares New Session on the issue a tab shows while it has no session. Draws nothing: only it reads the host's sessions.
struct IssueSessionPreparation: View {
    let tabID: BrowserTabID
    let session: Session
    let store: DaemonStore
    @Environment(\.issueSessions) private var issues

    var body: some View {
        let tab = session.browserTabs?.first { $0.id == tabID }
        let item = tab.flatMap { WorkItemRecognizer.item(for: $0.url, projects: store.projects) }
        let offer = WorkItemOffer(item, in: session, among: store.sessions)
        Color.clear
            .accessibilityHidden(true)
            .task(id: offer) {
                if case .start(let item)? = offer { await issues?.prepare(item) }
            }
    }
}

/// The ⋯ menu's rows for the issue the page shows; none on any other page.
struct IssueMenuRows: View {
    let tab: PercolatorProtocol.BrowserTab?
    let session: Session
    let store: DaemonStore
    @Environment(\.issueSessions) private var issues

    var body: some View {
        if let issues, let item = tab.flatMap({ WorkItemRecognizer.item(for: $0.url, projects: store.projects) }) {
            Divider()
            if let offer = WorkItemOffer(item, in: session, among: store.sessions) {
                Button(offer.menuTitle, systemImage: offer.symbol) { issues.open(offer, session) }
                    .accessibilityIdentifier("browser-menu-start-session")
            }
            Button(WorkItemReference.menuTitle(for: item), systemImage: "text.insert") { issues.insertReference(item, session) }
                .disabled(session.defaultAgent == nil)
                .accessibilityIdentifier("browser-menu-insert-reference")
        }
    }
}
