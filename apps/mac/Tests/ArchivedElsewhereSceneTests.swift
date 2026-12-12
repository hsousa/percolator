import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// #1381: a session archived by another client or window moves this window off it; one it opened archived on purpose,
/// or one it is archiving itself, doesn't.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ArchivedElsewhereSceneTests {
    static let host = HostID(rawValue: "h")
    static let shown = SessionID(host: host, local: "s")
    static let earlier = SessionID(host: host, local: "earlier")
    static let project = ProjectID(host: host, local: "p")
    static let storeID = ObjectIdentifier(ArchivedElsewhereSceneTests.self)

    private static func watch(archived: Set<SessionID> = []) -> ArchiveWatch {
        ArchiveWatch(
            store: storeID, isConnected: true, sessions: [shown, earlier],
            archived: Dictionary(uniqueKeysWithValues: archived.map { ($0, project) }))
    }

    private func showing() -> SceneModel {
        let model = SceneModel()
        model.selectedSessionID = Self.earlier
        model.selectedSessionID = Self.shown
        return model
    }

    /// The store knows no sessions, so no visited one is live: the window lands on the project page.
    @Test func theShownSessionArchivedElsewhereLandsOnItsProjectPage() {
        let model = showing()
        let store = DaemonStore(connector: HostScopeFixtures.NeverConnects())
        model.landOnArchived(Self.watch(archived: [Self.shown]), since: Self.watch(), in: store)
        #expect(model.state.selection == .project(Self.project))
    }

    @Test func anArchivedSessionOpenedOnPurposeStaysShown() {
        let model = showing()
        let store = DaemonStore(connector: HostScopeFixtures.NeverConnects())
        let archived = Self.watch(archived: [Self.shown])
        model.landOnArchived(archived, since: archived, in: store)
        #expect(model.selectedSessionID == Self.shown)
    }

    /// `WorkspaceActions.archive` lands after its answer and times the row's fade.
    @Test func aSessionThisWindowIsArchivingIsLeftToItsArchive() {
        let model = showing()
        model.archiving.insert(Self.shown)
        let store = DaemonStore(connector: HostScopeFixtures.NeverConnects())
        model.landOnArchived(Self.watch(archived: [Self.shown]), since: Self.watch(), in: store)
        #expect(model.selectedSessionID == Self.shown)
    }

    @Test func aSessionArchivedElsewhereLeavesTheHistoryOfAWindowNotShowingIt() {
        let model = showing()
        let store = DaemonStore(connector: HostScopeFixtures.NeverConnects())
        model.landOnArchived(Self.watch(archived: [Self.earlier]), since: Self.watch(), in: store)
        #expect(model.selectedSessionID == Self.shown)
        #expect(!model.canGoBack)
    }
}
