import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct BrowserServerRowTests {
    static let host = HostID(rawValue: "h")
    static let terminal = TerminalID(host: host, local: "t")
    static let agent = AgentID(host: host, local: "a")

    static func server(_ port: Int, _ name: String, pid: Int32 = 1, source: ServerSource = .terminal(terminal)) -> DiscoveredServer {
        DiscoveredServer(port: port, url: "http://localhost:\(port)", processName: name, pid: pid, source: source)
    }

    @Test func rowsShowTheProcessPortAndSource() throws {
        let row = try #require(BrowserServerRow.rows([Self.server(5173, "node", source: .agent(Self.agent))]).first)
        #expect(row.name == "node")
        #expect(row.portText == ":5173")
        #expect(row.sourceText == "Agent")
        #expect(row.url == URL(string: "http://localhost:5173"))
        #expect(row.accessibilityID == "browser-server-5173")
        #expect(BrowserServerRow.sourceText(.terminal(Self.terminal)) == "Terminal")
    }

    @Test func rowsAreOnePerPortLowestFirst() {
        let rows = BrowserServerRow.rows([
            Self.server(8080, "python3", pid: 3),
            Self.server(3000, "node", pid: 1),
            Self.server(8080, "ruby", pid: 2),
        ])
        #expect(rows.map(\.port) == [3000, 8080])
        // Same port twice: the name sorting first is kept, so the row never flips between two pushes.
        #expect(rows.map(\.name) == ["node", "python3"])
    }

    @Test func aBlankNameReadsServer() {
        #expect(BrowserServerRow.rows([Self.server(4000, "  ")]).first?.name == "Server")
        #expect(BrowserServerRow.rows([Self.server(4000, "\n\t \n")]).first?.name == "Server")
        #expect(BrowserServerRow.rows([Self.server(4000, " vite\n")]).first?.name == "vite")
    }

    @Test(arguments: ["", "http://local host:4000/a b", "http://[::1"])
    func aBadURLFallsBackToLocalhost(url: String) {
        let bad = DiscoveredServer(port: 4000, url: url, processName: "x", pid: 1, source: .terminal(Self.terminal))
        #expect(BrowserServerRow.rows([bad]).first?.url == URL(string: "http://localhost:4000"))
    }

    @Test func noServersNoRows() {
        #expect(BrowserServerRow.rows([]).isEmpty)
    }

    @Test func serversShowLoadingUntilTheFirstSnapshotThenTheListOrEmpty() {
        #expect(BrowserServersContent.of(phase: nil, hasServers: false) == .loading)
        #expect(BrowserServersContent.of(phase: .loading, hasServers: false) == .loading)
        #expect(BrowserServersContent.of(phase: .live, hasServers: false) == .empty)
        #expect(BrowserServersContent.of(phase: .live, hasServers: true) == .list)
        // Reconnecting keeps the last list; with none, it is still looking.
        #expect(BrowserServersContent.of(phase: .reconnecting, hasServers: true) == .list)
        #expect(BrowserServersContent.of(phase: .reconnecting, hasServers: false) == .loading)
        #expect(BrowserServersContent.of(phase: .unavailable("x"), hasServers: false) == .empty)
    }

    @Test func theEmptyTabShowsTheServersSectionWhileLooking() {
        #expect(BrowserEmptyState.layout(servers: .loading, hasRecents: false) == .sections(servers: true, recent: false))
        #expect(BrowserEmptyState.layout(servers: .empty, hasRecents: false) == .newTab)
        #expect(BrowserEmptyState.layout(servers: .empty, hasRecents: true) == .sections(servers: false, recent: true))
        #expect(BrowserEmptyState.layout(servers: .list, hasRecents: true) == .sections(servers: true, recent: true))
    }

    @Test func theTabFollowsPortsOnlyWhileEmptyOrThePopoverShows() {
        #expect(BrowserTabView.shouldFollowPorts(isEmpty: true, popoverShown: false))
        #expect(BrowserTabView.shouldFollowPorts(isEmpty: false, popoverShown: true))
        #expect(BrowserTabView.shouldFollowPorts(isEmpty: true, popoverShown: true))
        #expect(!BrowserTabView.shouldFollowPorts(isEmpty: false, popoverShown: false))
    }
}
