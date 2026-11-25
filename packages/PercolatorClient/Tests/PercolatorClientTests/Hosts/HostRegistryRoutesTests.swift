import Foundation
import Testing
@testable import PercolatorClient

/// Several routes per remote host: storage, hostile files, `recordGoodRoute`, and URL edits.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostRegistryRoutesTests {
    private let a = URL(string: "wss://a.example.com/p")!
    private let b = URL(string: "ws://192.168.1.5:7777")!
    private let c = URL(string: "wss://c.example.com")!
    private let key = Data(repeating: 7, count: 32).base64EncodedString()

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "percolator-routes-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func make(_ directory: URL) -> HostRegistry {
        HostRegistry(file: directory.appending(path: "hosts.json"), secrets: InMemorySecretStore())
    }

    private func writeFile(_ directory: URL, _ json: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: directory.appending(path: "hosts.json"))
    }

    private func rawHosts(_ directory: URL) throws -> [[String: Any]] {
        let data = try Data(contentsOf: directory.appending(path: "hosts.json"))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(root["hosts"] as? [[String: Any]])
    }

    private func loaded(_ entryFields: String) throws -> RemoteHost {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFile(directory, #"{"version":1,"hosts":[{"id":"h-00000001","name":"A",\#(entryFields)}]}"#)
        return try #require(make(directory).hosts.first)
    }

    // MARK: Add

    @Test func addWithSeveralRoutesAndPinnedKeyPersists() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try make(directory).add(name: "Mac", urls: [a, b, c], pinnedKey: key)
        #expect(host.urls == [a, b, c])
        #expect(host.url == a)
        #expect(host.pinnedHostKey == key)
        let reloaded = try #require(make(directory).hosts.first)
        #expect(reloaded.urls == [a, b, c])
        #expect(reloaded.pinnedHostKey == key)
    }

    @Test func addRejectsBadRouteSets() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        #expect(throws: HostRegistryError.invalidURL) { try registry.add(name: "x", urls: []) }
        #expect(throws: HostRegistryError.invalidURL) { try registry.add(name: "x", urls: [a, URL(string: "https://x.com")!]) }
        let nine = (1...9).map { URL(string: "wss://h\($0).example.com")! }
        #expect(throws: HostRegistryError.invalidURL) { try registry.add(name: "x", urls: nine) }
        #expect(throws: HostRegistryError.duplicateURL) { try registry.add(name: "x", urls: [a, URL(string: "WSS://A.example.com:443/p/")!]) }
        #expect(throws: HostRegistryError.invalidKey) { try registry.add(name: "x", urls: [a], pinnedKey: "nope") }
        #expect(registry.hosts.isEmpty)
    }

    @Test func addRejectsARouteAnotherHostHas() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        try registry.add(name: "One", urls: [a, b])
        #expect(throws: HostRegistryError.duplicateURL) { try registry.add(name: "Two", urls: [c, b]) }
        #expect(throws: HostRegistryError.duplicateURL) { try registry.add(name: "Two", url: b) }
        #expect(registry.hosts.count == 1)
    }

    @Test func singleRouteAddKeepsTheOldFileShape() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try make(directory).add(name: "Mac", url: a)
        let entry = try #require(try rawHosts(directory).first)
        #expect(entry["url"] as? String == a.absoluteString)
        #expect(entry["urls"] == nil)
        #expect(entry["lastGoodURL"] == nil)
    }

    @Test func severalRoutesWriteUrlAsTheFirstRouteAndUrls() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try make(directory).add(name: "Mac", urls: [a, b])
        let entry = try #require(try rawHosts(directory).first)
        #expect(entry["url"] as? String == a.absoluteString)
        #expect(entry["urls"] as? [String] == [a.absoluteString, b.absoluteString])
    }

    // MARK: Load

    @Test func olderFileWithoutUrlsLoadsAsOneRoute() throws {
        let host = try loaded(#""url":"ws://a:1""#)
        #expect(host.urls == [URL(string: "ws://a:1")!])
    }

    @Test func hostileUrlsNeverLoseTheHost() throws {
        let first = URL(string: "ws://a:1")!
        for fields in [
            #""url":"ws://a:1","urls":"ws://b:2""#,
            #""url":"ws://a:1","urls":{"x":1}"#,
            #""url":"ws://a:1","urls":null"#,
            #""url":"ws://a:1","urls":[1,null,["x"]]"#
        ] {
            let host = try loaded(fields)
            #expect(host.url == first, "\(fields)")
            #expect(host.urls == [first], "\(fields)")
        }
    }

    @Test func loadSkipsInvalidAndDuplicateRoutesAndCapsAtEight() throws {
        let host = try loaded(
            #""url":"ws://a:1","urls":["ws://a:1","https://bad:2",7,"ws://b:2","WS://B:2/","ws://c:3","ws://d:4","ws://e:5","ws://f:6","ws://g:7","ws://h:8","ws://i:9"]"#
        )
        #expect(host.urls.map(\.absoluteString) == ["ws://a:1", "ws://b:2", "ws://c:3", "ws://d:4", "ws://e:5", "ws://f:6", "ws://g:7", "ws://h:8"])
    }

    @Test func urlsThatDisagreeWithUrlPutUrlFirst() throws {
        let host = try loaded(#""url":"ws://a:1","urls":["ws://b:2","ws://a:1","ws://c:3"]"#)
        #expect(host.url.absoluteString == "ws://a:1")
        #expect(host.urls.map(\.absoluteString) == ["ws://a:1", "ws://b:2", "ws://c:3"])
    }

    @Test func invalidUrlStillDropsTheHostVerbatim() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFile(directory, #"{"version":1,"hosts":[{"id":"h-00000001","name":"A","url":"https://x","urls":["ws://b:2"]}]}"#)
        let registry = make(directory)
        #expect(registry.hosts.isEmpty)
        try registry.add(name: "B", url: a)
        #expect(try rawHosts(directory).count == 2)
    }

    @Test func routeDuplicatedAcrossHostsOnLoadIsDroppedFromTheLaterHost() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFile(directory, """
        {"version":1,"hosts":[
        {"id":"h-00000001","name":"A","url":"ws://a:1","urls":["ws://a:1","ws://shared:9"]},
        {"id":"h-00000002","name":"B","url":"ws://b:2","urls":["ws://b:2","ws://shared:9"]}]}
        """)
        let registry = make(directory)
        #expect(registry.hosts.map(\.urls.count) == [2, 1])
    }

    @Test func anEarlierHostsExtraRouteNeverDropsALaterHost() throws {
        // A's second route is B's first: B is kept whole and A loses only that extra route.
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFile(directory, """
        {"version":1,"hosts":[
        {"id":"h-00000001","name":"A","url":"ws://a:1","urls":["ws://a:1","ws://b:2","ws://a2:1"]},
        {"id":"h-00000002","name":"B","url":"ws://b:2","urls":["ws://b:2","ws://a2:1","ws://b2:2"]}]}
        """)
        let registry = make(directory)
        #expect(registry.hosts.map(\.id) == ["h-00000001", "h-00000002"])
        #expect(registry.hosts.first?.urls.map(\.absoluteString) == ["ws://a:1", "ws://a2:1"])
        #expect(registry.hosts.last?.urls.map(\.absoluteString) == ["ws://b:2", "ws://b2:2"])
    }

    // MARK: Merge

    @Test func mergeRoutesAppendsNewRoutesAfterTheExistingOnesAndCapsAtEight() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "Mac", urls: [a, b], pinnedKey: key)
        let more = ["d", "e", "f", "g", "h", "i", "j"].map { URL(string: "wss://\($0).example.com")! }
        let merged = try registry.mergeRoutes(host.id, urls: [URL(string: "WSS://A.example.com:443/p/")!, c] + more)
        let expected = [a, b, c] + more.prefix(5)
        #expect(merged.urls == expected)
        #expect(make(directory).host(host.id)?.urls == expected)
        #expect(make(directory).host(host.id)?.pinnedHostKey == key)
    }

    @Test func mergeRoutesValidatesBeforeSaving() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "Mac", urls: [a])
        try registry.add(name: "Other", url: c)
        #expect(throws: HostRegistryError.invalidURL) { try registry.mergeRoutes(host.id, urls: [b, URL(string: "http://x")!]) }
        #expect(throws: HostRegistryError.duplicateURL) { try registry.mergeRoutes(host.id, urls: [b, c]) }
        #expect(throws: HostRegistryError.unknownHost) { try registry.mergeRoutes("h-ffffffff", urls: [b]) }
        #expect(make(directory).host(host.id)?.urls == [a])
        // Nothing new: nothing changes.
        #expect(try registry.mergeRoutes(host.id, urls: [a]).urls == [a])
    }

    // MARK: Last good route

    @Test func recordGoodRoutePersistsAndOrdersRoutes() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "Mac", urls: [a, b, c])
        #expect(host.routes == [a, b, c])
        try registry.recordGoodRoute(host.id, url: c)
        #expect(registry.host(host.id)?.lastGoodURL == c)
        #expect(registry.host(host.id)?.routes == [c, a, b])
        #expect(registry.host(host.id)?.urls == [a, b, c])
        let reloaded = try #require(make(directory).hosts.first)
        #expect(reloaded.lastGoodURL == c)
        #expect(reloaded.routes == [c, a, b])
    }

    @Test func recordGoodRouteIgnoresNonRoutesAndFailsForUnknownHosts() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "Mac", urls: [a, b])
        try registry.recordGoodRoute(host.id, url: c)
        #expect(registry.host(host.id)?.lastGoodURL == nil)
        #expect(throws: HostRegistryError.unknownHost) { try registry.recordGoodRoute("h-ffffffff", url: a) }
    }

    @Test func recordGoodRouteDoesNotSaveWhenUnchanged() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "Mac", urls: [a, b])
        try registry.recordGoodRoute(host.id, url: b)
        let file = directory.appending(path: "hosts.json")
        let stamp = Date(timeIntervalSince1970: 1_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        try registry.recordGoodRoute(host.id, url: b)
        let modified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(modified == stamp)
    }

    @Test func lastGoodURLThatIsNoRouteIsDroppedOnLoad() throws {
        let host = try loaded(#""url":"ws://a:1","urls":["ws://a:1","ws://b:2"],"lastGoodURL":"ws://zzz:9""#)
        #expect(host.lastGoodURL == nil)
        #expect(host.routes.map(\.absoluteString) == ["ws://a:1", "ws://b:2"])
    }

    // MARK: Updates

    @Test func updateURLReplacesOnlyTheFirstRoute() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "Mac", urls: [a, b])
        let new = URL(string: "wss://new.example.com")!
        try registry.updateURL(host.id, url: new)
        #expect(registry.host(host.id)?.urls == [new, b])
        #expect(registry.host(host.id)?.url == new)
        try registry.update(host.id, url: a)
        #expect(registry.host(host.id)?.urls == [a, b])
        #expect(throws: HostRegistryError.duplicateURL) { try registry.updateURL(host.id, url: b) }
        #expect(registry.host(host.id)?.urls == [a, b])
    }

    @Test func updateURLRejectsAnotherHostsAnyRoute() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        try registry.add(name: "One", urls: [a, b])
        let two = try registry.add(name: "Two", url: c)
        #expect(throws: HostRegistryError.duplicateURL) { try registry.updateURL(two.id, url: b) }
    }

    @Test func updateOntoTheHostsOwnOtherRouteIsADuplicate() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "Mac", urls: [a, b])
        let before = registry.hosts
        #expect(throws: HostRegistryError.duplicateURL) { try registry.update(host.id, url: b) }
        #expect(throws: HostRegistryError.duplicateURL) { try registry.update(host.id, name: "Renamed", url: b) }
        #expect(registry.hosts == before)
        #expect(make(directory).hosts == before)
    }

    @Test func updateRoutesReplacesAllAndKeepsLastGoodOnlyIfStillARoute() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "Mac", urls: [a, b])
        try registry.recordGoodRoute(host.id, url: b)
        try registry.updateRoutes(host.id, urls: [c, b])
        #expect(registry.host(host.id)?.urls == [c, b])
        #expect(registry.host(host.id)?.url == c)
        #expect(registry.host(host.id)?.lastGoodURL == b)
        try registry.updateRoutes(host.id, urls: [a])
        #expect(registry.host(host.id)?.lastGoodURL == nil)
        let entry = try #require(try rawHosts(directory).first)
        #expect(entry["urls"] == nil)
        #expect(entry["url"] as? String == a.absoluteString)
    }

    @Test func updateRoutesValidates() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "Mac", urls: [a, b])
        try registry.add(name: "Other", url: c)
        #expect(throws: HostRegistryError.invalidURL) { try registry.updateRoutes(host.id, urls: []) }
        #expect(throws: HostRegistryError.invalidURL) { try registry.updateRoutes(host.id, urls: [URL(string: "http://x")!]) }
        #expect(throws: HostRegistryError.duplicateURL) { try registry.updateRoutes(host.id, urls: [a, a]) }
        #expect(throws: HostRegistryError.duplicateURL) { try registry.updateRoutes(host.id, urls: [a, c]) }
        #expect(throws: HostRegistryError.unknownHost) { try registry.updateRoutes("h-ffffffff", urls: [a]) }
        #expect(registry.host(host.id)?.urls == [a, b])
    }
}
