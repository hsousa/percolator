import Foundation
import OSLog
@testable import PercolatorClient
import PercolatorProtocol
import Testing

@Suite(.timeLimit(.minutes(1)))
struct LogExportTests {
    private static let utc = TimeZone(identifier: "UTC")!
    private static let at = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00:00 UTC

    private var header: LogExport.Header {
        LogExport.Header(
            app: "Percolator 26.1 (1234)", flavor: "release", protocolVersion: 172, protocolWindow: "150-172", exportedAt: Self.at,
            hosts: [
                .init(name: "Studio", ref: "remote:abc", state: "connected", peerProtocol: 171, daemonVersion: "26.1"),
                .init(name: "Laptop", ref: "remote:def", state: "reconnecting(attempt: 3)", peerProtocol: nil, daemonVersion: nil),
            ]
        )
    }

    @Test func rendersTheHeaderThenOneLinePerEntry() {
        let lines = [
            LogExport.Line(date: Self.at.addingTimeInterval(-60), level: "notice", subsystem: "dev.percolator.client", category: "link", message: "connected"),
            LogExport.Line(date: Self.at.addingTimeInterval(-1.5), level: "error", subsystem: "dev.percolator.ui", category: "x", message: "two\nlines"),
        ]
        let text = LogExport.render(header: header, lines: lines, timeZone: Self.utc)
        #expect(text == """
            Percolator 26.1 (1234), flavor release
            Protocol 172 (window 150-172)
            Exported 2027-01-15 08:00:00.000 +0000
            Hosts:
              Studio [remote:abc]: connected, protocol 171, daemon 26.1
              Laptop [remote:def]: reconnecting(attempt: 3)

            2027-01-15 07:59:00.000 notice dev.percolator.client/link: connected
            2027-01-15 07:59:58.500 error dev.percolator.ui/x: two
                lines

            """)
    }

    @Test func saysWhenThereAreNoHostsOrEntries() {
        var empty = header
        empty.hosts = []
        let text = LogExport.render(header: empty, lines: [], timeZone: Self.utc)
        #expect(text.contains("Hosts: none\n"))
        #expect(text.hasSuffix("\n(no entries)\n"))
    }

    @Test func keepsOnlyPercolatorSubsystems() {
        #expect(LogExport.keeps(subsystem: "dev.percolator.client"))
        #expect(LogExport.keeps(subsystem: "dev.percolator.perf"))
        #expect(!LogExport.keeps(subsystem: "dev.percolatorx"))
        #expect(!LogExport.keeps(subsystem: "com.apple.network"))
        #expect(!LogExport.keeps(subsystem: ""))
    }

    @Test func fileNameCarriesTheExportTime() {
        #expect(LogExport.fileName(at: Self.at, timeZone: Self.utc) == "Percolator-Logs-2027-01-15-080000.txt")
    }

    @Test func hostStateNamesTheStatusAndLinkWithoutKeysOrCodes() {
        let changed = LogExport.state(status: .hostKeyChanged(expected: "secretA", actual: "secretB"), link: .blocked(reason: "host key changed"))
        #expect(changed == "hostKeyChanged, link blocked")
        let pairing = PairingInfo(id: "p1", code: "123456", deviceName: "Phone", expiresAt: Self.at)
        let awaiting = LogExport.state(status: .awaitingPairing(pairing), link: .connecting)
        #expect(awaiting == "awaitingPairing, link connecting")
        #expect(LogExport.state(status: .connected, link: .connected(daemonVersion: "26.1")) == "connected, link connected")
        #expect(LogExport.state(status: .connecting, link: .reconnecting(attempt: 3)) == "connecting, link reconnecting (attempt 3)")
        #expect(LogExport.state(status: .appOutdated, link: .versionMismatch) == "appOutdated, link versionMismatch")
        #expect(LogExport.state(status: .connecting, link: .stopped) == "connecting, link stopped")
    }

    @MainActor @Test func hostsDescribesEachConnectionAndNamesItsStoresLog() async throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let welcome = HostFixtures.welcome(host: "a", sessions: [], seq: 1)
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: welcome))
        let hosts = HostsStore(local: nil, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
        let connection = try #require(hosts.connection(for: a.ref))
        #expect(try #require(hosts.connection(for: b.ref)).store.logName == b.ref.rawValue)
        #expect(connection.store.logName == a.ref.rawValue)
        try #require(hosts.connection(for: a.ref)).start()
        await waitUntil { connection.status == .connected }
        let described = LogExport.hosts(of: hosts)
        let first = try #require(described.first { $0.ref == a.ref.rawValue })
        #expect(first.name == "A")
        #expect(first.state == "connected, link connected")
        #expect(first.peerProtocol == welcome.protocolVersion)
        #expect(first.daemonVersion == welcome.daemonVersion)
        let second = try #require(described.first { $0.ref == b.ref.rawValue })
        #expect(second.state == "connecting, link connecting")
        #expect(second.peerProtocol == nil)
        #expect(second.daemonVersion == nil)
    }

    @Test func collectsThisProcessesPercolatorEntriesOnly() async throws {
        let token = UUID().uuidString
        Logger(subsystem: "dev.percolator.client", category: "log-export-test").notice("kept \(token, privacy: .public)")
        Logger(subsystem: "com.example.other", category: "log-export-test").notice("dropped \(token, privacy: .public)")
        let lines = try await LogExport.collect(since: Date().addingTimeInterval(-300))
        let mine = lines.filter { $0.message.contains(token) }
        #expect(mine.map(\.message) == ["kept \(token)"])
        #expect(mine.first?.subsystem == "dev.percolator.client")
        #expect(mine.first?.category == "log-export-test")
        #expect(mine.first?.level == "notice")
    }
}
