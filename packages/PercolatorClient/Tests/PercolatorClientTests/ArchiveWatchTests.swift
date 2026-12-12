import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #1381: a window follows sessions archived anywhere, but only a live → archived change between two connected reads
/// of one store moves it; archived sessions it merely learns about (connect, host switch) never do.
@Suite(.timeLimit(.minutes(1))) struct ArchiveWatchTests {
    static let project = Fixtures.project()
    static let a = Fixtures.session("a", in: project).id
    static let b = Fixtures.session("b", in: project).id
    final class Store {}
    static let store = ObjectIdentifier(Store.self)
    static let otherStore = ObjectIdentifier(ArchiveWatchTests.self)

    private static func watch(
        store: ObjectIdentifier = store, connected: Bool = true, sessions: Set<SessionID> = [a, b], archived: Set<SessionID> = []
    ) -> ArchiveWatch {
        ArchiveWatch(
            store: store, isConnected: connected, sessions: sessions,
            archived: Dictionary(uniqueKeysWithValues: archived.map { ($0, project.id) }))
    }

    @Test func aLiveSessionTurningArchivedIsNewlyArchived() {
        let found = Self.watch(archived: [Self.a]).newlyArchived(since: Self.watch())
        #expect(found.map(\.session) == [Self.a])
        #expect(found.map(\.project) == [Self.project.id])
    }

    @Test func anAlreadyArchivedSessionIsNot() {
        let before = Self.watch(archived: [Self.a])
        #expect(Self.watch(archived: [Self.a]).newlyArchived(since: before).isEmpty)
    }

    @Test func aSessionFirstListedArchivedIsNot() {
        let before = Self.watch(sessions: [Self.b])
        #expect(Self.watch(archived: [Self.a]).newlyArchived(since: before).isEmpty)
    }

    @Test func anotherStoreOrADisconnectedReadMovesNothing() {
        let archived = Self.watch(archived: [Self.a])
        #expect(archived.newlyArchived(since: Self.watch(store: Self.otherStore)).isEmpty)
        #expect(archived.newlyArchived(since: Self.watch(connected: false)).isEmpty)
        #expect(Self.watch(connected: false, archived: [Self.a]).newlyArchived(since: Self.watch()).isEmpty)
    }

    @Test func aRestoredSessionIsNotNewlyArchived() {
        #expect(Self.watch().newlyArchived(since: Self.watch(archived: [Self.a])).isEmpty)
    }
}
