import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The iOS host settings page (#1099): identity, connection, projects while connected, Unpair.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostSettingsPageModelTests {
    typealias F = HostFixtures

    @Test func aHostThatIsNotConnectedShowsOnlyItsStateAndUnpair() throws {
        let hosts = F.remoteOnlyHosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let page = HostSettingsPageModel(studio)
        #expect(page.name == "Studio")
        #expect(page.dot == .connecting)
        #expect(page.status == "Connecting")
        #expect(page.route == "studio.example.com")
        #expect(page.version == nil)
        #expect(page.projects.isEmpty)
        #expect(!page.showsHostSections)
        #expect(page.canUnpair)
    }

    @Test func aConnectedHostShowsItsVersionProjectsAndSections() async throws {
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(local: nil, registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))) { _, _ in
            F.SessionsConnector(host: "studio", sessions: [(.idle, false)])
        }
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        hosts.startAll()
        defer { Task { await hosts.stopAll() } }
        #expect(await F.eventually { studio.status == .connected })
        let page = HostSettingsPageModel(studio)
        #expect(page.dot == .connected)
        #expect(page.status == "Connected")
        #expect(page.version == "test")
        #expect(page.projects.map(\.name) == ["p"])
        #expect(page.showsHostSections)
        #expect(page.canUnpair)
    }

    /// The demo host (#485) isn't in the registry: nothing to unpair (its bar offers Pair).
    @Test func theDemoHostCannotBeUnpaired() {
        let hosts = F.remoteOnlyHosts()
        let demo = hosts.startDemo(connector: F.NeverConnects(), name: "Demo")
        defer { Task { await hosts.stopAll() } }
        #expect(!HostSettingsPageModel(demo).canUnpair)
    }

    @Test func projectsAreInNameOrder() {
        let host = HostID(rawValue: "h")
        let projects = ["website", "Percolator", "api"].map {
            Project(id: ProjectID(host: host, local: $0), name: $0, path: "/\($0)", isGitRepository: false)
        }
        #expect(HostSettingsPageModel.rows(of: projects).map(\.name) == ["api", "Percolator", "website"])
    }

    @Test func theRouteNamesItsNetwork() throws {
        #expect(HostSettingsPageModel.route(try #require(URL(string: "ws://studio.local:7420"))) == "studio.local · Local network")
        #expect(HostSettingsPageModel.route(try #require(URL(string: "ws://192.168.1.4:7420"))) == "192.168.1.4 · Local network")
        #expect(HostSettingsPageModel.route(try #require(URL(string: "wss://studio.tail1.ts.net"))) == "studio.tail1.ts.net · Tailscale")
        #expect(HostSettingsPageModel.route(try #require(URL(string: "wss://studio.example.com/p"))) == "studio.example.com")
    }
}
