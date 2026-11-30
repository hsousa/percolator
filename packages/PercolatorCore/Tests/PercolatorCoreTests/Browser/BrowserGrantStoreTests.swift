import Foundation
import PercolatorProtocol
import Testing
@_spi(Testing) import PercolatorStore
@testable import PercolatorCore

/// The persisted per-project, per-site browser grants (#321).
@Suite(.timeLimit(.minutes(1))) struct BrowserGrantStoreTests {
    private let temp: TempDir
    private let database: DaemonDatabase

    init() throws {
        temp = try TempDir()
        database = try testDatabase(in: temp.url)
    }

    /// A store on a database opened anew, as a restarted daemon's.
    private func restarted() throws -> BrowserGrantStore { BrowserGrantStore(database: try testDatabase(in: temp.url)) }

    private func seed(project: String = "/p", site: String, _ json: String) throws {
        try seedRow(database, .browserGrant, owner: project, id: site, json)
    }

    @Test func decisionsPersistAcrossInstances() async throws {
        defer { temp.remove() }
        let first = BrowserGrantStore(database: database)
        await first.set(project: "/p", site: "example.com", .allow)
        await first.set(project: "/p", site: "evil.test", .deny)
        let second = try restarted()
        #expect(await second.decision(project: "/p", site: "example.com") == .allow)
        #expect(await second.decision(project: "/p", site: "evil.test") == .deny)
        #expect(await second.decision(project: "/p", site: "other.test") == nil)
    }

    @Test func aSetStoresOneRowPerProjectAndSite() async throws {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/p", site: "b.com", .deny)
        #expect(try storedRows(database, .browserGrant, owner: "/p") == ["a.com": #""allow""#, "b.com": #""deny""#])
        #expect(try database.entities(.browserGrant).count == 2)
    }

    @Test func revokeRemovesOnlyThatSite() async throws {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/p", site: "b.com", .allow)
        await store.revoke(project: "/p", site: "a.com")
        #expect(try await restarted().decision(project: "/p", site: "a.com") == nil)
        #expect(await store.decision(project: "/p", site: "b.com") == .allow)
        await store.revoke(project: "/p", site: "missing.com")
        #expect(await store.hasGrants(project: "/p"))
    }

    @Test func removeProjectDeletesOnlyThatProjectsRows() async throws {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/p", site: "b.com", .deny)
        await store.set(project: "/q", site: "a.com", .deny)
        try seed(site: "damaged.com", "nonsense")
        await store.removeProject("/p")
        #expect(try storedRows(database, .browserGrant, owner: "/p").isEmpty)
        #expect(try storedRows(database, .browserGrant, owner: "/q") == ["a.com": #""deny""#])
        #expect(try await restarted().grants(project: "/p").isEmpty)
        #expect(await store.decision(project: "/q", site: "a.com") == .deny)
    }

    @Test func keysAreExactSitesNotOrigins() async {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "example.com", .allow)
        #expect(await store.decision(project: "/p", site: "example.com") == .allow)
        #expect(await store.decision(project: "/p", site: "www.example.com") == nil)
    }

    @Test func oneBadEntryIsDroppedAndSiblingsKept() async throws {
        defer { temp.remove() }
        try seed(site: "x.com", #""maybe""#)
        try seed(site: "a.com", #""allow""#)
        try seed(site: "b.com", #""deny""#)
        try seed(site: "c.com", "5")
        try seed(project: "/q", site: "a.com", "nope")
        let store = BrowserGrantStore(database: database)
        #expect(await store.grants(project: "/p") == [
            BrowserSiteGrant(site: "a.com", decision: .allow), BrowserSiteGrant(site: "b.com", decision: .deny)
        ])
        #expect(await store.decision(project: "/p", site: "x.com") == nil)
        #expect(await !store.hasGrants(project: "/q"))
    }

    @Test(arguments: [#""Deny""#, "deny", #"{"decision":"allow"}"#, #"["allow"]"#, "true", "null"])
    func aWrongShapeRowIsNoGrantAndLeavesTheLookupIncomplete(json: String) async throws {
        defer { temp.remove() }
        try seed(site: "a.com", json)
        let store = BrowserGrantStore(database: database)
        #expect(await store.grants(project: "/p").isEmpty)
        let found = await store.lookup(project: "/p", site: "a.com", broader: [])
        #expect(found.decision == nil)
        #expect(!found.complete)
        #expect(try storedRows(database, .browserGrant) == ["a.com": json], "reading writes nothing")
    }

    @Test func aDamagedRowIsRemovedByTheNextSetOfItsProject() async throws {
        defer { temp.remove() }
        try seed(site: "bad.com", #""Deny""#)
        try seed(project: "/q", site: "bad.com", #""Deny""#)
        let store = BrowserGrantStore(database: database)
        #expect(await !store.lookup(project: "/p", site: "a.com", broader: []).complete)
        await store.set(project: "/p", site: "a.com", .allow)
        let found = await store.lookup(project: "/p", site: "a.com", broader: [])
        #expect(found.decision == .allow)
        #expect(found.complete)
        #expect(try storedRows(database, .browserGrant, owner: "/p") == ["a.com": #""allow""#])
        #expect(try storedRows(database, .browserGrant, owner: "/q") == ["bad.com": #""Deny""#])
    }

    @Test func hostileKeysAreDropped() async throws {
        defer { temp.remove() }
        let longSite = String(repeating: "a", count: 300)
        let longProject = "/" + String(repeating: "p", count: 5000)
        try seed(site: longSite, #""allow""#)
        try seed(site: "", #""allow""#)
        try seed(site: "ok.com", #""allow""#)
        try seed(project: longProject, site: "a.com", #""allow""#)
        try seed(project: "", site: "a.com", #""allow""#)
        let store = BrowserGrantStore(database: database)
        #expect(await store.grants(project: "/p") == [BrowserSiteGrant(site: "ok.com", decision: .allow)])
        #expect(await store.decision(project: "/p", site: longSite) == nil)
        #expect(await !store.hasGrants(project: longProject))
        #expect(await !store.hasGrants(project: ""))
    }

    @Test func projectsAreIndependent() async {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/q", site: "a.com", .deny)
        #expect(await store.decision(project: "/p", site: "a.com") == .allow)
        #expect(await store.decision(project: "/q", site: "a.com") == .deny)
    }

    @Test func setReplacesThePriorDecisionForTheSite() async throws {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/p", site: "a.com", .deny)
        #expect(try await restarted().grants(project: "/p") == [BrowserSiteGrant(site: "a.com", decision: .deny)])
    }

    @Test func hasGrantsTracksTheProject() async {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        #expect(await !store.hasGrants(project: "/p"))
        await store.set(project: "/p", site: "a.com", .deny)
        #expect(await store.hasGrants(project: "/p"))
        #expect(await !store.hasGrants(project: "/q"))
        await store.revoke(project: "/p", site: "a.com")
        #expect(await !store.hasGrants(project: "/p"))
    }

    @Test func concurrentSetsLoseNothing() async throws {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask { await store.set(project: "/p\(index % 3)", site: "site\(index).com", index.isMultiple(of: 2) ? .allow : .deny) }
            }
        }
        let fresh = try restarted()
        var total = 0
        for project in 0..<3 { total += await fresh.grants(project: "/p\(project)").count }
        #expect(total == 50)
    }

    @Test func aDenyIsKeptAfterASetOnAnotherProject() async throws {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "a.com", .deny)
        await store.set(project: "/q", site: "a.com", .allow)
        #expect(try await restarted().decision(project: "/p", site: "a.com") == .deny)
    }

    /// No database, or one whose grants can't be read.
    enum Unusable: CaseIterable { case noDatabase, unreadable }

    @Test(arguments: Unusable.allCases)
    func unusableGrantsKeepDecisionsInMemoryForTheRun(_ unusable: Unusable) async throws {
        defer { temp.remove() }
        if unusable == .unreadable { try database.dropTable(.browserGrant) }
        let usable = unusable == .noDatabase ? nil : database
        let store = BrowserGrantStore(database: usable)
        #expect(await !store.isPersisted())
        #expect(await store.grants(project: "/p").isEmpty)
        #expect(await !store.lookup(project: "/p", site: "a.com", broader: []).complete)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/p", site: "b.com", .deny)
        #expect(await store.decision(project: "/p", site: "a.com") == .allow)
        #expect(await store.decision(project: "/p", site: "b.com") == .deny)
        #expect(await store.hasGrants(project: "/p"))
        #expect(await store.grants(project: "/p") == [BrowserSiteGrant(site: "a.com", decision: .allow), BrowserSiteGrant(site: "b.com", decision: .deny)])
        let found = await store.lookup(project: "/p", site: "x.b.com", broader: ["b.com"])
        #expect(found.decision == .deny)
        #expect(!found.complete)
        #expect(await !store.isPersisted())
        await store.revoke(project: "/p", site: "a.com")
        #expect(await store.decision(project: "/p", site: "a.com") == nil)
        await store.removeProject("/p")
        #expect(await !store.hasGrants(project: "/p"))
        await store.set(project: "/p", site: "b.com", .deny)
        // Another instance (a restart) starts without the overlay.
        #expect(await BrowserGrantStore(database: usable).decision(project: "/p", site: "b.com") == nil)
    }

    @Test func aSetWhoseWriteFailsHoldsTheDecisionForTheRun() async throws {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        try database.blockWrites(to: .browserGrant)
        await store.set(project: "/p", site: "a.com", .deny)
        #expect(await store.decision(project: "/p", site: "a.com") == .deny)
        #expect(await store.grants(project: "/p") == [BrowserSiteGrant(site: "a.com", decision: .deny)])
        #expect(await store.hasGrants(project: "/p"))
        #expect(try storedRows(database, .browserGrant).isEmpty)
        #expect(try await restarted().decision(project: "/p", site: "a.com") == nil, "never persisted")
        await store.revoke(project: "/p", site: "a.com")
        #expect(await store.decision(project: "/p", site: "a.com") == nil)
        #expect(await !store.hasGrants(project: "/p"))
    }

    @Test func aDenyThatCantBeWrittenBeatsTheStoredAllow() async throws {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "a.com", .allow)
        try database.blockWrites(to: .browserGrant)
        await store.set(project: "/p", site: "a.com", .deny)
        #expect(await store.decision(project: "/p", site: "a.com") == .deny)
        #expect(await store.lookup(project: "/p", site: "a.com", broader: []).decision == .deny)
        #expect(try storedRows(database, .browserGrant) == ["a.com": #""allow""#])
        // A later write of another site doesn't lose the held deny.
        try database.allowWrites(to: .browserGrant)
        await store.set(project: "/p", site: "b.com", .allow)
        #expect(await store.decision(project: "/p", site: "a.com") == .deny)
    }

    enum Revocation: CaseIterable { case site, project }

    @Test(arguments: Revocation.allCases)
    func aRevocationThatCantBeWrittenHoldsForTheRun(_ revocation: Revocation) async throws {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "a.com", .allow)
        try database.blockWrites(to: .browserGrant)
        await revoke(revocation, in: store)
        #expect(await store.decision(project: "/p", site: "a.com") == nil)
        #expect(await store.lookup(project: "/p", site: "a.com", broader: []).decision == nil)
        #expect(await store.grants(project: "/p").isEmpty)
        #expect(await !store.hasGrants(project: "/p"))
        #expect(try storedRows(database, .browserGrant) == ["a.com": #""allow""#])
        // The next write that succeeds takes the revoked row with it.
        try database.allowWrites(to: .browserGrant)
        await store.set(project: "/p", site: "b.com", .deny)
        #expect(try storedRows(database, .browserGrant) == ["b.com": #""deny""#])
    }

    @Test(arguments: Revocation.allCases)
    func aRevocationWhileUnreadableOutlastsTheOutage(_ revocation: Revocation) async throws {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "a.com", .allow)
        try database.hideTable(.browserGrant)
        await revoke(revocation, in: store)
        try database.unhideTable(.browserGrant)
        #expect(await store.decision(project: "/p", site: "a.com") == nil)
        #expect(await store.grants(project: "/p").isEmpty)
    }

    private func revoke(_ revocation: Revocation, in store: BrowserGrantStore) async {
        switch revocation {
        case .site: await store.revoke(project: "/p", site: "a.com")
        case .project: await store.removeProject("/p")
        }
    }

    @Test func aHealthyDatabaseIsPersisted() async {
        defer { temp.remove() }
        let store = BrowserGrantStore(database: database)
        #expect(await store.isPersisted(), "no rows yet is fine")
        await store.set(project: "/p", site: "a.com", .allow)
        #expect(await store.isPersisted())
    }
}
