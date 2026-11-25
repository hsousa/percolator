import Foundation
import Testing
@testable import PercolatorClient

/// Routes a host advertises in its welcome: kept apart from typed ones, merged (listed first, omitted old ones while
/// there is room), capped.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostRegistryAdvertisedTests {
    private let a = URL(string: "wss://a.example.com/p")!
    private let b = URL(string: "ws://192.168.1.5:7777")!
    private let c = URL(string: "ws://192.168.1.6:7777")!
    private let d = URL(string: "ws://10.0.0.7:7777")!
    private let e = URL(string: "ws://10.0.0.8:7777")!
    /// Typed routes that fill half the cap: tests written for room left after them.
    private let pad = (1...HostRegistry.maxRoutes / 2).map { URL(string: "wss://pad\($0).example.com")! }

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "percolator-adv-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func make(_ directory: URL) -> HostRegistry {
        HostRegistry(file: directory.appending(path: "hosts.json"), secrets: InMemorySecretStore())
    }

    @Test func advertisedRoutesFollowTypedOnesAndOmittedOnesStayWhileThereIsRoom() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a] + pad).id
        let typed = [a] + pad
        try registry.applyAdvertised(id, urls: [b, c], carrying: nil)
        #expect(registry.host(id)?.urls == typed + [b, c])
        #expect(registry.host(id)?.advertisedURLs == [b, c])
        // b and c are briefly absent: kept after the listed one, in their old order.
        try registry.applyAdvertised(id, urls: [d], carrying: nil)
        #expect(registry.host(id)?.urls == typed + [d, b, c])
        #expect(registry.host(id)?.advertisedURLs == [d, b, c])
        #expect(make(directory).host(id)?.advertisedURLs == [d, b, c])
        // The cap needs a slot: listed ones win it, the last omitted one goes.
        try registry.applyAdvertised(id, urls: [e, d], carrying: nil)
        #expect(registry.host(id)?.urls == typed + [e, d, b])
        #expect(registry.host(id)?.advertisedURLs == [e, d, b])
    }

    @Test func theCapKeepsTypedFirst() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a, b, c] + pad).id
        try registry.applyAdvertised(id, urls: [d, e], carrying: nil)
        #expect(registry.host(id)?.urls == [a, b, c] + pad + [d])
        #expect(registry.host(id)?.advertisedURLs == [d])

        let full = try registry.add(name: "Full", urls: (1...HostRegistry.maxRoutes).map { URL(string: "wss://f\($0).example.com")! }).id
        let before = registry.host(full)
        try registry.applyAdvertised(full, urls: [e], carrying: nil)
        #expect(registry.host(full) == before)
    }

    @Test func theCarryingRouteIsKeptAndComesFirstWhenTight() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a]).id
        try registry.applyAdvertised(id, urls: [b], carrying: nil)
        try registry.applyAdvertised(id, urls: [c], carrying: b)
        #expect(registry.host(id)?.urls == [a, b, c])
        #expect(registry.host(id)?.advertisedURLs == [b, c])

        let tight = try registry.add(name: "Tight", urls: [URL(string: "wss://t1.example.com")!, URL(string: "wss://t2.example.com")!] + pad).id
        try registry.applyAdvertised(tight, urls: [d], carrying: nil)
        try registry.applyAdvertised(tight, urls: [e, URL(string: "ws://10.0.0.9:7777")!, URL(string: "ws://10.0.0.10:7777")!], carrying: d)
        let urls = try #require(registry.host(tight)?.urls)
        try #require(urls.count == HostRegistry.maxRoutes)
        #expect(urls[6] == d)
        #expect(urls[7] == e)
    }

    @Test func carryingThatIsNotAHostOriginRouteIsIgnored() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a]).id
        try registry.applyAdvertised(id, urls: [b], carrying: a)
        #expect(registry.host(id)?.urls == [a, b])
        try registry.applyAdvertised(id, urls: [c], carrying: a)
        #expect(registry.host(id)?.urls == [a, c, b])
    }

    @Test func unusableRoutesAreSkipped() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let other = try registry.add(name: "Other", urls: [URL(string: "ws://10.9.9.9:1")!]).id
        let id = try registry.add(name: "Mac", urls: [a]).id
        let junk = [
            URL(string: "ws://127.0.0.1:1")!, URL(string: "ws://[::1]:1")!, URL(string: "ws://localhost:1")!,
            URL(string: "http://example.com")!, URL(string: "ws:///nohost")!, URL(string: "ws://10.9.9.9:1")!,
        ]
        try registry.applyAdvertised(id, urls: junk + [b, URL(string: "WS://192.168.1.5:7777/")!, c], carrying: nil)
        #expect(registry.host(id)?.urls == [a, b, c])
        #expect(registry.host(other)?.urls == [URL(string: "ws://10.9.9.9:1")!])
    }

    @Test func nothingUsableChangesAndSavesNothing() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a]).id
        try registry.applyAdvertised(id, urls: [b], carrying: nil)
        let file = directory.appending(path: "hosts.json")
        try FileManager.default.removeItem(at: file)
        try registry.applyAdvertised(id, urls: [], carrying: nil)
        try registry.applyAdvertised(id, urls: [URL(string: "ws://127.0.0.1:1")!], carrying: nil)
        try registry.applyAdvertised(id, urls: [b], carrying: nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(registry.host(id)?.urls == [a, b])
    }

    @Test func unknownHostAndReadOnlyThrow() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        #expect(throws: HostRegistryError.unknownHost) { try registry.applyAdvertised("h-00000000", urls: [b], carrying: nil) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"version":99,"hosts":[]}"#.utf8).write(to: directory.appending(path: "hosts.json"))
        let readOnly = make(directory)
        #expect(throws: HostRegistryError.readOnly) { try readOnly.applyAdvertised("h-00000000", urls: [b], carrying: nil) }
    }

    @Test func lastGoodSurvivesWhileARouteAndIsClearedWhenDropped() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a] + pad).id
        try registry.applyAdvertised(id, urls: [b, c], carrying: nil)
        try registry.recordGoodRoute(id, url: b)
        try registry.applyAdvertised(id, urls: [b, d], carrying: nil)
        #expect(registry.host(id)?.lastGoodURL == b)
        try registry.applyAdvertised(id, urls: [e, URL(string: "ws://10.0.0.9:1")!, URL(string: "ws://10.0.0.10:1")!], carrying: nil)
        #expect(registry.host(id)?.urls.contains(b) == false)
        #expect(registry.host(id)?.lastGoodURL == nil)
    }

    @Test func anAdvertisementCanReplaceTheFirstRoute() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a], hostOrigin: true).id
        #expect(registry.host(id)?.advertisedURLs == [a])
        try registry.applyAdvertised(id, urls: [b, c], carrying: nil)
        #expect(registry.host(id)?.urls == [b, c, a])
        #expect(registry.host(id)?.url == b)
    }

    @Test func hostOriginAddAndMergeMarkRoutesAdvertised() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a, b], hostOrigin: true).id
        #expect(registry.host(id)?.advertisedURLs == [a, b])
        try registry.mergeRoutes(id, urls: [c], hostOrigin: true)
        #expect(registry.host(id)?.urls == [c, a, b], "the link's routes first")
        #expect(registry.host(id)?.advertisedURLs == [c, a, b])
        let typed = try registry.add(name: "Typed", urls: [d]).id
        try registry.mergeRoutes(typed, urls: [e])
        #expect(registry.host(typed)?.advertisedURLs.isEmpty == true)
        #expect(registry.host(typed)?.urls == [d, e])
    }

    @Test func updateRoutesMakesEveryRouteTyped() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a, b], hostOrigin: true).id
        try registry.updateRoutes(id, urls: [a, b, c])
        #expect(registry.host(id)?.urls == [a, b, c])
        #expect(registry.host(id)?.advertisedURLs.isEmpty == true)
        #expect(make(directory).host(id)?.advertisedURLs.isEmpty == true)
        try registry.applyAdvertised(id, urls: [d], carrying: nil)
        #expect(registry.host(id)?.urls == [a, b, c, d])
        #expect(registry.host(id)?.advertisedURLs == [d])
    }

    @Test(arguments: [
        "ws://127.1:1", "ws://0.0.0.0:1", "ws://[::]:1", "ws://[0:0:0:0:0:0:0:1]:1", "ws://[::ffff:127.0.0.1]:1",
        "ws://localhost.:1", "ws://LOCALHOST:1", "ws://127.0.0.2:1", "ws://[::1]:1", "ws://127.255.255.254:1",
        "ws://0x7f.0.0.1:1", "ws://[0000:0000:0000:0000:0000:ffff:7f00:0001]:1", "ws://a.localhost:1",
    ])
    func loopbackSpellingsAreSkipped(spelling: String) throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a]).id
        try registry.applyAdvertised(id, urls: [URL(string: spelling)!, b], carrying: nil)
        #expect(registry.host(id)?.urls == [a, b])
    }

    @Test func publicAddressesAreNotLoopback() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a]).id
        let ok = ["ws://128.0.0.1:1", "ws://[2001:db8::1]:1", "ws://[::ffff:10.0.0.1]:1", "ws://localhost.example.com:1"]
        try registry.applyAdvertised(id, urls: ok.map { URL(string: $0)! }, carrying: nil)
        #expect(registry.host(id)?.urls.count == 1 + ok.count)
    }

    @Test func hostOriginAddAndMergeKeepALoopbackLinkRoute() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let loop = URL(string: "ws://127.0.0.1:7777")!
        let id = try registry.add(name: "Mac", urls: [loop], hostOrigin: true).id
        #expect(registry.host(id)?.advertisedURLs == [loop])
    }

    @Test func replacingAnAdvertisedFirstRouteMakesTheNewOneTyped() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a, b], hostOrigin: true).id
        try registry.updateURL(id, url: c)
        #expect(registry.host(id)?.urls == [c, b])
        #expect(registry.host(id)?.advertisedURLs == [b])
        try registry.update(id, url: d)
        #expect(registry.host(id)?.urls == [d, b])
        #expect(registry.host(id)?.advertisedURLs == [b])
        var host = RemoteHost(id: "h-00000001", name: "x", urls: [a, b], advertisedURLs: [a, b])
        host.url = e
        #expect(host.urls == [e, b])
        #expect(host.advertisedURLs == [b])
    }

    @Test func loadKeepsAdvertisedConsistentWhenRoutesAreDropped() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let first = RemoteHost(id: "h-00000001", name: "A", urls: [a] + pad + [b, c, d, e], advertisedURLs: [b, d, e])
        let second = RemoteHost(id: "h-00000002", name: "B", urls: [URL(string: "ws://10.1.1.1:1")!, c], advertisedURLs: [c])
        let hosts = try JSONSerialization.jsonObject(with: JSONEncoder().encode([first, second]))
        let root: [String: Any] = ["version": 1, "hosts": hosts]
        try JSONSerialization.data(withJSONObject: root).write(to: directory.appending(path: "hosts.json"))
        let registry = make(directory)
        // The cap drops e; c is a duplicate (the first host keeps it), so the second host's copy goes too.
        let one = try #require(registry.host("h-00000001"))
        let two = try #require(registry.host("h-00000002"))
        #expect(one.urls == [a] + pad + [b, c, d])
        #expect(one.advertisedURLs == [b, d])
        #expect(two.urls == [URL(string: "ws://10.1.1.1:1")!])
        #expect(two.advertisedURLs.isEmpty)
        for host in registry.hosts { #expect(Set(host.advertisedURLs).isSubset(of: Set(host.urls))) }
    }

    @Test func aCarryingOnlyReorderThatChangesNothingSavesNothing() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a]).id
        try registry.applyAdvertised(id, urls: [b, c], carrying: nil)
        let file = directory.appending(path: "hosts.json")
        try FileManager.default.removeItem(at: file)
        try registry.applyAdvertised(id, urls: [b, c], carrying: b)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(registry.host(id)?.urls == [a, b, c])
    }

    @Test func persistenceRoundTripsAndToleratesHostileValues() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a]).id
        try registry.applyAdvertised(id, urls: [b], carrying: nil)
        #expect(make(directory).host(id)?.advertisedURLs == [b])

        let encoded = try JSONEncoder().encode(RemoteHost(id: "h-00000001", name: "x", urls: [a, b]))
        #expect(!String(decoding: encoded, as: UTF8.self).contains("advertisedURLs"))
        #expect(try JSONDecoder().decode(RemoteHost.self, from: encoded).advertisedURLs.isEmpty)

        func decode(_ value: String) throws -> RemoteHost {
            let json = #"{"id":"h-00000001","name":"A","url":"wss://a.example.com/p","urls":["wss://a.example.com/p","ws://192.168.1.5:7777"],"advertisedURLs":\#(value)}"#
            return try JSONDecoder().decode(RemoteHost.self, from: Data(json.utf8))
        }
        #expect(try decode(#""text""#).advertisedURLs.isEmpty)
        #expect(try decode("[1,2]").advertisedURLs.isEmpty)
        #expect(try decode(#"["ws://elsewhere.example.com", "ws://192.168.1.5:7777", 3]"#).advertisedURLs == [b])
        #expect(try decode("null").advertisedURLs.isEmpty)
    }

    @Test func setAdvertisedKeepsOnlyRoutes() {
        var host = RemoteHost(id: "h-00000001", name: "x", urls: [a, b])
        host.setAdvertised([b, c])
        #expect(host.advertisedURLs == [b])
        host.setRoutes([a, c])
        #expect(host.advertisedURLs.isEmpty)
    }

    // MARK: Carrying route order

    @Test func connectingOverASecondListedRouteNeitherReordersNorSaves() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a]).id
        try registry.applyAdvertised(id, urls: [b, c], carrying: nil)
        let file = directory.appending(path: "hosts.json")
        try FileManager.default.removeItem(at: file)
        try registry.applyAdvertised(id, urls: [b, c], carrying: c)
        #expect(registry.host(id)?.urls == [a, b, c])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: Bounded input

    @Test func onlyABoundedPrefixAndAtMostMaxRoutesValidEntriesAreUsed() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let id = try registry.add(name: "Mac", urls: [a]).id
        let junk = Array(repeating: URL(string: "ws://127.0.0.1:1")!, count: HostRegistry.advertisedInputLimit)
        try registry.applyAdvertised(id, urls: junk + [b], carrying: nil)
        #expect(registry.host(id)?.urls == [a], "entries past the prefix are never looked at")
        let many = (1...50).map { URL(string: "ws://10.1.0.\($0):1")! }
        try registry.applyAdvertised(id, urls: many, carrying: nil)
        #expect(registry.host(id)?.urls == [a] + many.prefix(HostRegistry.maxRoutes - 1))
        #expect(HostRegistry.maxRoutes == 8)
    }

    // MARK: Re-invite links

    @Test func aReinviteLinkReplacesStaleHostOriginRoutes() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let stale = (1...8).map { URL(string: "ws://10.2.0.\($0):1")! }
        let id = try registry.add(name: "Mac", urls: stale, hostOrigin: true).id
        try registry.mergeRoutes(id, urls: [b, c], hostOrigin: true)
        #expect(registry.host(id)?.urls == [b, c] + stale.prefix(6))
        #expect(registry.host(id)?.advertisedURLs == [b, c] + stale.prefix(6))

        let reported = (1...7).map { URL(string: "ws://10.3.0.\($0):1")! }
        let mixed = try registry.add(name: "Mixed", urls: [a]).id
        try registry.applyAdvertised(mixed, urls: reported, carrying: nil)
        try registry.mergeRoutes(mixed, urls: [d, e], hostOrigin: true)
        #expect(registry.host(mixed)?.urls == [a, d, e] + reported.prefix(5), "typed kept, the link next, then old host-origin ones")
        #expect(registry.host(mixed)?.advertisedURLs == [d, e] + reported.prefix(5))
    }

    @Test func aReinviteLinkNeverReplacesTypedRoutes() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let typed = (1...8).map { URL(string: "ws://10.4.0.\($0):1")! }
        let id = try registry.add(name: "Mac", urls: typed).id
        try registry.mergeRoutes(id, urls: [b], hostOrigin: true)
        #expect(registry.host(id)?.urls == typed)
        #expect(registry.host(id)?.advertisedURLs.isEmpty == true)
    }

    // MARK: Routes another host holds

    @Test func aLinkTakesARouteAnotherHostOnlyHoldsAsHostOrigin() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let old = try registry.add(name: "Old", urls: [a]).id
        try registry.applyAdvertised(old, urls: [b], carrying: nil)
        let new = try registry.add(name: "New", urls: [b, c], hostOrigin: true).id
        #expect(registry.host(old)?.urls == [a])
        #expect(registry.host(old)?.advertisedURLs.isEmpty == true)
        #expect(registry.host(new)?.urls == [b, c])
        #expect(make(directory).host(old)?.urls == [a], "saved")

        // The same through a re-invite.
        try registry.applyAdvertised(old, urls: [d], carrying: nil)
        try registry.mergeRoutes(new, urls: [d], hostOrigin: true)
        #expect(registry.host(old)?.urls == [a])
        #expect(registry.host(new)?.urls == [d, b, c])
    }

    @Test func aLinkRouteAnotherHostTypedOrNeedsIsADuplicate() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let typedHost = try registry.add(name: "Typed", urls: [a]).id
        #expect(throws: HostRegistryError.duplicateURL) { try registry.add(name: "New", urls: [a], hostOrigin: true) }
        let target = try registry.add(name: "Target", urls: [e]).id
        #expect(throws: HostRegistryError.duplicateURL) { try registry.mergeRoutes(target, urls: [a], hostOrigin: true) }
        // Another host's only route, even a host-origin one: it is never left with none.
        let lone = try registry.add(name: "Lone", urls: [b], hostOrigin: true).id
        #expect(throws: HostRegistryError.duplicateURL) { try registry.add(name: "New", urls: [b], hostOrigin: true) }
        #expect(throws: HostRegistryError.duplicateURL) { try registry.mergeRoutes(target, urls: [b], hostOrigin: true) }
        #expect(registry.host(lone)?.urls == [b])
        #expect(registry.host(typedHost)?.urls == [a])
        #expect(registry.host(target)?.urls == [e])
        // A typed add still refuses another host's host-origin route.
        try registry.applyAdvertised(typedHost, urls: [c], carrying: nil)
        #expect(throws: HostRegistryError.duplicateURL) { try registry.add(name: "Typed 2", urls: [c]) }
        #expect(registry.hosts.count == 3)
    }

    // MARK: Change notices

    @Test func changesAreAnnouncedPerHost() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        var changed: [String] = []
        registry.hostChanged = { changed.append($0) }
        let old = try registry.add(name: "Old", urls: [a]).id
        try registry.applyAdvertised(old, urls: [b], carrying: nil)
        #expect(changed.last == old)
        changed = []
        try registry.applyAdvertised(old, urls: [b], carrying: nil)
        #expect(changed.isEmpty, "no change, no notice")
        let new = try registry.add(name: "New", urls: [b], hostOrigin: true).id
        #expect(changed.contains(old) && changed.contains(new))
    }
}
