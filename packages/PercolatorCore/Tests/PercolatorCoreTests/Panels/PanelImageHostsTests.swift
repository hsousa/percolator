import Foundation
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
import Testing
@testable import PercolatorCore

/// The hosts a person allowed per panel (#1663), and the bounded picture cache.
@Suite(.timeLimit(.minutes(1))) struct PanelImageHostsTests {
    private static let host = HostID(rawValue: "h")
    private static let prs = PanelImageKey(scope: .host, panel: "prs")
    private static let project = ProjectID(host: host, local: "p")

    private func database() throws -> (TempDir, DaemonDatabase) {
        let dir = try TempDir()
        return (dir, try DaemonDatabase.open(at: dir.url.appending(path: "daemon.sqlite")))
    }

    @Test func anAllowedHostSurvivesARestartInItsPanelAlone() throws {
        let (dir, database) = try database()
        defer { dir.remove() }
        let hosts = PanelImageHosts(database: database, host: Self.host)
        #expect(!hosts.allows("a.example", for: Self.prs))
        try hosts.set("b.example", allowed: true, for: Self.prs)
        try hosts.set("a.example", allowed: true, for: Self.prs)
        let projects = PanelImageKey(scope: .project(Self.project), panel: "prs")
        try hosts.set("c.example", allowed: true, for: projects)

        let again = PanelImageHosts(database: database, host: Self.host)
        #expect(again.hosts(of: Self.prs) == ["a.example", "b.example"] && again.hosts(of: projects) == ["c.example"])
        #expect(!again.allows("c.example", for: Self.prs) && !again.allows("sub.a.example", for: Self.prs))
        #expect(again.hosts(of: PanelImageKey(scope: .host, panel: "other")).isEmpty)

        try again.set("a.example", allowed: false, for: Self.prs)
        try again.set("b.example", allowed: false, for: Self.prs)
        #expect(try storedRows(database, .panelImageHost, owner: "").isEmpty)
        #expect(!again.allows("a.example", for: Self.prs))
    }

    @Test func aRowThatDoesntReadAllowsNothing() throws {
        let (dir, database) = try database()
        defer { dir.remove() }
        try seedRow(database, .panelImageHost, id: "prs", "not json")
        try seedRow(database, .panelImageHost, id: "odd", #"["ok.example","https://evil.example","UPPER.example",""]"#)
        let hosts = PanelImageHosts(database: database, host: Self.host)
        #expect(hosts.hosts(of: Self.prs).isEmpty)
        #expect(hosts.hosts(of: PanelImageKey(scope: .host, panel: "odd")) == ["ok.example"])
    }

    @Test func whatCantBeSavedIsntAllowed() throws {
        let (dir, database) = try database()
        defer { dir.remove() }
        try database.blockWrites(to: .panelImageHost)
        let hosts = PanelImageHosts(database: database, host: Self.host)
        #expect(throws: (any Error).self) { try hosts.set("a.example", allowed: true, for: Self.prs) }
        #expect(!hosts.allows("a.example", for: Self.prs))
        let none = PanelImageHosts(database: nil, host: Self.host)
        #expect(throws: ProtocolError.self) { try none.set("a.example", allowed: true, for: Self.prs) }
        #expect(!none.allows("a.example", for: Self.prs))
    }

    @Test func aPanelHasAtMostSoManyHosts() throws {
        let (dir, database) = try database()
        defer { dir.remove() }
        let full = (0..<PanelImageHosts.maxHosts).map { "\"h\($0).example\"" }.joined(separator: ",")
        try seedRow(database, .panelImageHost, id: "prs", "[\(full)]")
        let hosts = PanelImageHosts(database: database, host: Self.host)
        #expect(throws: ProtocolError.self) { try hosts.set("more.example", allowed: true, for: Self.prs) }
        try hosts.set("h0.example", allowed: false, for: Self.prs)
        try hosts.set("more.example", allowed: true, for: Self.prs)
    }

    @Test func theCacheDropsTheLeastRecentlyShown() {
        func key(_ url: String) -> PanelImageCache.Key { PanelImageCache.Key(panel: Self.prs, url: url) }
        var cache = PanelImageCache(limit: 10)
        cache.store(Data(count: 4), for: key("a"))
        cache.store(Data(count: 4), for: key("b"))
        #expect(cache.data(for: key("a")) != nil)
        cache.store(Data(count: 4), for: key("c"))
        #expect(cache.data(for: key("b")) == nil && cache.data(for: key("a")) != nil && cache.bytes == 8)
        cache.store(Data(count: 11), for: key("d"))
        #expect(cache.data(for: key("d")) == nil && cache.bytes == 8)
        cache.store(Data(count: 2), for: key("a"))
        #expect(cache.bytes == 6)
        cache.remove { $0.url == "a" }
        #expect(cache.bytes == 4 && cache.data(for: key("a")) == nil)
    }
}
