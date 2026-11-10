import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The persisted per-project, per-site browser grants (#321).
@Suite(.timeLimit(.minutes(1))) struct BrowserGrantStoreTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "grants-\(UUID().uuidString)").appending(path: "browser-grants.json")
    }

    private func clean(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    private func writeRaw(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test(.timeLimit(.minutes(1)))
    func decisionsPersistAcrossInstances() async {
        let url = tempURL(); defer { clean(url) }
        let first = BrowserGrantStore(url: url)
        await first.set(project: "/p", site: "example.com", .allow)
        await first.set(project: "/p", site: "evil.test", .deny)
        let second = BrowserGrantStore(url: url)
        #expect(await second.decision(project: "/p", site: "example.com") == .allow)
        #expect(await second.decision(project: "/p", site: "evil.test") == .deny)
        #expect(await second.decision(project: "/p", site: "other.test") == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func revokeRemovesOnlyThatSite() async {
        let url = tempURL(); defer { clean(url) }
        let store = BrowserGrantStore(url: url)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/p", site: "b.com", .allow)
        await store.revoke(project: "/p", site: "a.com")
        #expect(await BrowserGrantStore(url: url).decision(project: "/p", site: "a.com") == nil)
        #expect(await store.decision(project: "/p", site: "b.com") == .allow)
        await store.revoke(project: "/p", site: "missing.com")
        #expect(await store.hasGrants(project: "/p"))
    }

    @Test(.timeLimit(.minutes(1)))
    func removeProjectDropsAllItsGrantsOnly() async {
        let url = tempURL(); defer { clean(url) }
        let store = BrowserGrantStore(url: url)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/q", site: "a.com", .deny)
        await store.removeProject("/p")
        #expect(await BrowserGrantStore(url: url).grants(project: "/p").isEmpty)
        #expect(await store.decision(project: "/q", site: "a.com") == .deny)
    }

    @Test(.timeLimit(.minutes(1)))
    func keysAreExactSitesNotOrigins() async {
        let url = tempURL(); defer { clean(url) }
        let store = BrowserGrantStore(url: url)
        await store.set(project: "/p", site: "example.com", .allow)
        #expect(await store.decision(project: "/p", site: "example.com") == .allow)
        #expect(await store.decision(project: "/p", site: "www.example.com") == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewerVersionReadsEmptyAndIsNeverOverwritten() async throws {
        let url = tempURL(); defer { clean(url) }
        let text = #"{"version":2,"grants":{"/p":{"a.com":"allow"}}}"#
        try writeRaw(text, to: url)
        let before = try Data(contentsOf: url)
        let store = BrowserGrantStore(url: url)
        #expect(await store.decision(project: "/p", site: "a.com") == nil)
        #expect(await !store.hasGrants(project: "/p"))
        await store.set(project: "/p", site: "b.com", .allow)
        await store.revoke(project: "/p", site: "a.com")
        await store.removeProject("/p")
        #expect(try Data(contentsOf: url) == before)
    }

    @Test(.timeLimit(.minutes(1)))
    func malformedJSONReadsEmptyAndIsLeftAlone() async throws {
        let url = tempURL(); defer { clean(url) }
        try writeRaw("{not json", to: url)
        let before = try Data(contentsOf: url)
        let store = BrowserGrantStore(url: url)
        #expect(await store.grants(project: "/p").isEmpty)
        await store.set(project: "/p", site: "a.com", .allow)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test(.timeLimit(.minutes(1)))
    func anOversizedFileIsLeftAlone() async throws {
        let url = tempURL(); defer { clean(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let big = Data(#"{"version":1,"grants":{},"pad":""#.utf8) + Data(repeating: 0x61, count: BrowserGrantStore.maxFileBytes) + Data(#""}"#.utf8)
        try big.write(to: url)
        let store = BrowserGrantStore(url: url)
        #expect(await store.grants(project: "/p").isEmpty)
        await store.set(project: "/p", site: "a.com", .allow)
        #expect(try Data(contentsOf: url) == big)
    }

    @Test(.timeLimit(.minutes(1)))
    func oneBadEntryIsDroppedAndSiblingsKept() async throws {
        let url = tempURL(); defer { clean(url) }
        try writeRaw(#"{"version":1,"grants":{"/p":{"x.com":"maybe","a.com":"allow","b.com":"deny","c.com":5},"/q":"nope"}}"#, to: url)
        let store = BrowserGrantStore(url: url)
        #expect(await store.grants(project: "/p") == [
            BrowserSiteGrant(site: "a.com", decision: .allow), BrowserSiteGrant(site: "b.com", decision: .deny)
        ])
        #expect(await store.decision(project: "/p", site: "x.com") == nil)
        #expect(await !store.hasGrants(project: "/q"))
    }

    @Test(.timeLimit(.minutes(1)))
    func hostileKeysAreDropped() async throws {
        let url = tempURL(); defer { clean(url) }
        let longSite = String(repeating: "a", count: 300)
        let longProject = "/" + String(repeating: "p", count: 5000)
        try writeRaw(
            #"{"version":1,"grants":{"/p":{"\#(longSite)":"allow","":"allow","ok.com":"allow"},"\#(longProject)":{"a.com":"allow"}}}"#, to: url
        )
        let store = BrowserGrantStore(url: url)
        #expect(await store.grants(project: "/p") == [BrowserSiteGrant(site: "ok.com", decision: .allow)])
        #expect(await store.decision(project: "/p", site: longSite) == nil)
        #expect(await !store.hasGrants(project: longProject))
    }

    @Test(.timeLimit(.minutes(1)))
    func projectsAreIndependent() async {
        let url = tempURL(); defer { clean(url) }
        let store = BrowserGrantStore(url: url)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/q", site: "a.com", .deny)
        #expect(await store.decision(project: "/p", site: "a.com") == .allow)
        #expect(await store.decision(project: "/q", site: "a.com") == .deny)
    }

    @Test(.timeLimit(.minutes(1)))
    func setReplacesThePriorDecisionForTheSite() async {
        let url = tempURL(); defer { clean(url) }
        let store = BrowserGrantStore(url: url)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/p", site: "a.com", .deny)
        #expect(await BrowserGrantStore(url: url).grants(project: "/p") == [BrowserSiteGrant(site: "a.com", decision: .deny)])
    }

    @Test(.timeLimit(.minutes(1)))
    func hasGrantsTracksTheProject() async {
        let url = tempURL(); defer { clean(url) }
        let store = BrowserGrantStore(url: url)
        #expect(await !store.hasGrants(project: "/p"))
        await store.set(project: "/p", site: "a.com", .deny)
        #expect(await store.hasGrants(project: "/p"))
        #expect(await !store.hasGrants(project: "/q"))
        await store.revoke(project: "/p", site: "a.com")
        #expect(await !store.hasGrants(project: "/p"))
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentSetsLoseNothing() async {
        let url = tempURL(); defer { clean(url) }
        let store = BrowserGrantStore(url: url)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask { await store.set(project: "/p\(index % 3)", site: "site\(index).com", index.isMultiple(of: 2) ? .allow : .deny) }
            }
        }
        let fresh = BrowserGrantStore(url: url)
        var total = 0
        for project in 0..<3 { total += await fresh.grants(project: "/p\(project)").count }
        #expect(total == 50)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        #"{"grants":{"/p":{"a.com":"deny"}}}"#,
        #"{"version":"2","grants":{"/p":{"a.com":"deny"}}}"#,
        #"{"version":2.5,"grants":{"/p":{"a.com":"deny"}}}"#,
        #"{"version":0,"grants":{"/p":{"a.com":"deny"}}}"#,
        #"{"version":-1,"grants":{"/p":{"a.com":"deny"}}}"#,
        #"{"version":1,"grants":[["/p"]]}"#,
        #"{"version":1}"#,
        #"[{"version":1,"grants":{}}]"#
    ])
    func aWrongShapeFileReadsEmptyAndIsNeverOverwritten(text: String) async throws {
        let url = tempURL(); defer { clean(url) }
        try writeRaw(text, to: url)
        let before = try Data(contentsOf: url)
        let store = BrowserGrantStore(url: url)
        #expect(await store.grants(project: "/p").isEmpty)
        await store.set(project: "/p", site: "b.com", .allow)
        await store.revoke(project: "/p", site: "a.com")
        await store.removeProject("/p")
        #expect(try Data(contentsOf: url) == before)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDirectoryAtThePathReadsEmptyAndSetLeavesItAlone() async throws {
        let url = tempURL(); defer { clean(url) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = BrowserGrantStore(url: url)
        #expect(await store.grants(project: "/p").isEmpty)
        await store.set(project: "/p", site: "a.com", .deny)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        #expect(await store.grants(project: "/p") == [BrowserSiteGrant(site: "a.com", decision: .deny)], "held in memory for the run")
        #expect(await BrowserGrantStore(url: url).grants(project: "/p").isEmpty, "never persisted")
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnreadableFileReadsEmptyAndIsLeftAlone() async throws {
        let url = tempURL()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path); clean(url) }
        try writeRaw(#"{"version":1,"grants":{"/p":{"a.com":"deny"}}}"#, to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        let store = BrowserGrantStore(url: url)
        #expect(await store.grants(project: "/p").isEmpty)
        await store.set(project: "/p", site: "b.com", .allow)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(await BrowserGrantStore(url: url).grants(project: "/p") == [BrowserSiteGrant(site: "a.com", decision: .deny)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aWriteFailureIsSwallowed() async throws {
        let url = tempURL()
        let dir = url.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path); clean(url) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        let store = BrowserGrantStore(url: url)
        await store.set(project: "/p", site: "a.com", .deny)
        #expect(await store.grants(project: "/p").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func theFirstSetCreatesTheFileAndParentAtVersionOneWithMode0600() async throws {
        let url = tempURL(); defer { clean(url) }
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        await BrowserGrantStore(url: url).set(project: "/p", site: "a.com", .allow)
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(root["version"] as? Int == 1)
        let mode = try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        #expect(mode == 0o600)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDenyIsKeptAfterASetOnAnotherProject() async {
        let url = tempURL(); defer { clean(url) }
        let store = BrowserGrantStore(url: url)
        await store.set(project: "/p", site: "a.com", .deny)
        await store.set(project: "/q", site: "a.com", .allow)
        #expect(await BrowserGrantStore(url: url).decision(project: "/p", site: "a.com") == .deny)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnusableFileKeepsDecisionsInMemoryAndLeavesTheFileUntouched() async throws {
        for raw in [#"{"version":2,"grants":{}}"#, "not json"] {
            let url = tempURL(); defer { clean(url) }
            try writeRaw(raw, to: url)
            let store = BrowserGrantStore(url: url)
            #expect(await !store.isPersisted())
            await store.set(project: "/p", site: "a.com", .allow)
            await store.set(project: "/p", site: "b.com", .deny)
            #expect(await store.decision(project: "/p", site: "a.com") == .allow)
            #expect(await store.decision(project: "/p", site: "b.com") == .deny)
            #expect(await store.hasGrants(project: "/p"))
            #expect(await store.grants(project: "/p") == [BrowserSiteGrant(site: "a.com", decision: .allow), BrowserSiteGrant(site: "b.com", decision: .deny)])
            #expect(await !store.isPersisted())
            await store.revoke(project: "/p", site: "a.com")
            #expect(await store.decision(project: "/p", site: "a.com") == nil)
            await store.removeProject("/p")
            #expect(await !store.hasGrants(project: "/p"))
            #expect(try Data(contentsOf: url) == Data(raw.utf8), "bytes unchanged")
            // Another instance (a restart) starts without the overlay.
            #expect(await BrowserGrantStore(url: url).decision(project: "/p", site: "b.com") == nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aHealthyFileIsPersisted() async throws {
        let url = tempURL(); defer { clean(url) }
        let store = BrowserGrantStore(url: url)
        #expect(await store.isPersisted(), "no file yet is fine")
        await store.set(project: "/p", site: "a.com", .allow)
        #expect(await store.isPersisted())
    }

    @Test(.timeLimit(.minutes(1)))
    func theFileIsReplacedAtomicallyWith0600AndNoTempLeftover() async throws {
        let url = tempURL(); defer { clean(url) }
        try writeRaw(#"{"version":1,"grants":{}}"#, to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let store = BrowserGrantStore(url: url)
        await store.set(project: "/p", site: "a.com", .allow)
        await store.set(project: "/p", site: "b.com", .allow)
        let mode = try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        #expect(mode == 0o600)
        let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(names == ["browser-grants.json"], "\(names)")
    }
}
