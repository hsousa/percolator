import Darwin
import Foundation
@testable import PercolatorClient
@testable import PercolatorCore
import PercolatorProtocol
@testable import PercolatorUIHarnessKit
import Testing

/// The harness against the real `percolatord` built next to the test bundle: what a fixture holds, that the iOS app's
/// pairing path (`HostsStore.addHost(link:)`) reaches it, that fixtures run side by side, and that nothing outlives a
/// stop or a failed start.
@Suite(.timeLimit(.minutes(2))) struct FixtureFleetTests {
    static func daemon() throws -> URL {
        try #require(BundledExecutable.locate("percolatord"), "percolatord isn't built next to the test bundle")
    }

    static func fleet(root: URL, freePort: @escaping @Sendable () -> UInt16 = FixtureFleet.freeLoopbackPort) throws -> FixtureFleet {
        FixtureFleet(binary: try daemon(), homeRoot: root, startupTimeout: TestTiming.beyondTheTimeLimit, freePort: freePort)
    }

    static func homes(in root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix("pci-") }
    }

    @Test func aFixtureHoldsTheSpecAndPairsTheWayTheIOSAppDoes() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", sessions: ["main", "feature"]))
        #expect(info.project == "app")
        #expect(info.sessions.map(\.name) == ["app", "feature"])
        #expect(info.sessions.allSatisfy { $0.id.hasPrefix("\(info.hostID):") })
        let link = try PairingLink.parse(info.link)
        #expect(link.urls == ["ws://127.0.0.1:\(info.remotePort)"])

        let paired = try await Self.pairAsTheApp(link: link, in: temp.url)
        #expect(paired == .connected(sessions: 2))
        #expect(await fleet.stop(info.id))
    }

    /// A spec's group (#621): its projects (homes only) added and grouped first, the spec's project left top-level after it.
    @Test @MainActor func aGroupSpecAddsItsProjectsInOneGroupBeforeTheProject() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "loose", group: .init(name: "Work", projects: ["alpha", "beta"])))
        #expect(info.sessions.map(\.name) == ["loose"])

        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: temp.url.appending(path: "hosts-group.json"), secrets: secrets)
        let hosts = HostsStore(registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "UI test", clientKind: .test)
        let connection = try hosts.addHost(link: try PairingLink.parse(info.link))
        await waitUntil { connection.store.projects.count == 3 && !connection.store.sidebar.entries.isEmpty }
        let store = connection.store
        let model = SidebarModel(projects: store.projects, sessions: store.sidebarSessions, layout: store.sidebar)
        let shown = model.items.map { item in
            switch item {
            case .group(let header): "[\(header.name)]"
            case .project(let section): section.name
            }
        }
        #expect(shown == ["[Work]", "alpha", "beta", "loose"])
        await hosts.stopAll()
        #expect(await fleet.stop(info.id))
    }

    @Test func fixturesRunSideBySideAndStopAlone() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // Two fleets = two harnesses (parallel runs); both start at once.
        let first = try Self.fleet(root: temp.url)
        let second = try Self.fleet(root: temp.url)
        async let one = first.start(FixtureSpec())
        async let two = second.start(FixtureSpec())
        let (a, b) = try await (one, two)
        #expect(a.id != b.id && a.hostID != b.hostID && a.remotePort != b.remotePort && a.link != b.link)
        #expect(Self.homes(in: temp.url).count == 2)

        #expect(await first.stop(a.id))
        #expect(Self.homes(in: temp.url) == ["pci-\(b.id)"])
        #expect(!(await first.stop(a.id)))
        let paired = try await Self.pairAsTheApp(link: try PairingLink.parse(b.link), in: temp.url)
        #expect(paired == .connected(sessions: 1))
        await second.stopAll()
        #expect(Self.homes(in: temp.url).isEmpty)
        #expect(await second.ids.isEmpty)
    }

    @Test func stopEndsTheDaemonProcess() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // Through the fleet: its port-race retry keeps a parallel run's port grab from failing the test.
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec())
        let daemon = try #require(await fleet.daemon(info.id))
        let pid = try #require(await daemon.processIdentifier)
        #expect(await fleet.stop(info.id))
        #expect(!(await daemon.isRunning))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(Self.homes(in: temp.url).isEmpty)
        await daemon.stop()
    }

    @Test func aTakenPortIsRetriedWithAnother() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let held = try HeldPort()
        defer { held.close() }
        let ports = PortScript([held.port])
        let fleet = try Self.fleet(root: temp.url) { ports.next() }
        let info = try await fleet.start(FixtureSpec())
        #expect(info.remotePort != held.port)
        #expect(Self.homes(in: temp.url) == ["pci-\(info.id)"])
        await fleet.stopAll()
    }

    @Test func aPortTakenEveryTimeFailsAndLeavesNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let held = try HeldPort()
        defer { held.close() }
        let fleet = try Self.fleet(root: temp.url) { held.port }
        await #expect(throws: FixtureError.self) { try await fleet.start(FixtureSpec()) }
        #expect(Self.homes(in: temp.url).isEmpty)
        #expect(await fleet.ids.isEmpty)
    }

    @Test func aDaemonThatExitsAtStartupFailsAndLeavesNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let binary = temp.url.appending(path: "exits")
        try FakeExecutable.install("#!/bin/sh\necho 'cannot start' >&2\nexit 3\n", at: binary)
        let fleet = FixtureFleet(binary: binary, homeRoot: temp.url, startupTimeout: TestTiming.beyondTheTimeLimit)
        do {
            _ = try await fleet.start(FixtureSpec())
            Issue.record("start succeeded")
        } catch FixtureError.daemonExited(let log) {
            #expect(log.contains("cannot start"))
        }
        #expect(Self.homes(in: temp.url).isEmpty)
    }

    /// The executable's whole life: port file once listening, a fixture over HTTP, then on the stop signal every
    /// daemon stopped and the port file gone.
    @Test func theCommandServesUntilStoppedThenCleansUp() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let portFile = temp.url.appending(path: "port")
        let command = try HarnessCommand(arguments: [
            "--daemon", try Self.daemon().path, "--port-file", portFile.path, "--home-root", temp.url.path,
        ])
        let (stop, release) = AsyncStream.makeStream(of: Void.self)
        let running = Task { try await command.run { for await _ in stop { return } } }
        defer { release.finish() }
        #expect(await waitFor { FileManager.default.fileExists(atPath: portFile.path) })
        // `<port> <token>\n`: test.sh splits it with `read -r`.
        let contents = try String(contentsOf: portFile, encoding: .utf8)
        #expect(contents.hasSuffix("\n"))
        let fields = contents.split(separator: " ").map { $0.trimmingCharacters(in: .newlines) }
        try #require(fields.count == 2)
        let port = try #require(UInt16(fields[0]))
        let token = try #require(fields.last)
        #expect(token.count == 64)
        var post = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/daemons")!)
        post.httpMethod = "POST"
        let (_, refused) = try await URLSession.shared.data(for: post)
        #expect((refused as? HTTPURLResponse)?.statusCode == 401)
        #expect(Self.homes(in: temp.url).isEmpty)
        post.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: post)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let info = try JSONDecoder().decode(FixtureInfo.self, from: data)
        #expect(Self.homes(in: temp.url) == ["pci-\(info.id)"])

        release.yield()
        try await untilCancelled(running)
        #expect(Self.homes(in: temp.url).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: portFile.path))
    }

    @Test func theCommandFailsWhenItCannotWriteThePortFile() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let command = try HarnessCommand(arguments: [
            "--daemon", try Self.daemon().path, "--port-file", temp.url.appending(path: "missing/port").path,
        ])
        await #expect(throws: (any Error).self) { try await command.run {} }
    }

    /// A daemon that never answers and ignores SIGTERM: the start times out, and the stop escalates to SIGKILL.
    @Test func aDaemonThatHangsTimesOutAndIsKilled() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let binary = temp.url.appending(path: "hangs")
        try FakeExecutable.install("#!/bin/sh\ntrap '' TERM\nwhile :; do sleep 1; done\n", at: binary)
        let daemon = try FixtureDaemon(binary: binary, homeRoot: temp.url, remotePort: FixtureFleet.freeLoopbackPort())
        do {
            try await daemon.start(timeout: .milliseconds(300))
            Issue.record("start succeeded")
        } catch FixtureError.daemonDidNotStart {}
        let pid = try #require(await daemon.processIdentifier)
        await daemon.stop(grace: .milliseconds(300))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(Self.homes(in: temp.url).isEmpty)
    }

    @Test func theCommandRefusesADaemonThatIsNotExecutable() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let portFile = temp.url.appending(path: "port")
        let command = try HarnessCommand(arguments: ["--daemon", temp.url.appending(path: "missing").path, "--port-file", portFile.path])
        await #expect(throws: HarnessCommand.UsageError.self) { try await command.run {} }
        #expect(!FileManager.default.fileExists(atPath: portFile.path))
    }

    @Test func aFixtureWritesAnIsolatedHome() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let home = temp.url.appending(path: "h")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FixtureDaemon.writeFiles(into: home, hostID: "ui-x", remotePort: 4321)
        let config = try JSONValue.decode(try Data(contentsOf: home.appending(path: "config.json")))
        #expect(config["remote"]?["enabled"] == .bool(true))
        #expect(config["remote"]?["bind"] == .array([.string("127.0.0.1")]))
        #expect(config["remote"]?["port"] == .number(4321))
        #expect(config["claude"]?["binaryPath"] == .string(home.appending(path: "claude-stub").path))
        #expect(config["codex"]?["binaryPath"]?.stringValue?.hasPrefix("/nonexistent/") == true)
        #expect(config["linkPreviews"]?["generic"] == .bool(false))
        #expect(try String(contentsOf: home.appending(path: "host.json"), encoding: .utf8) == #"{"id":"ui-x"}"#)
        let environment = FixtureDaemon.environment(home: home)
        for key in ["PERCOLATOR_HOME", "HOME"] { #expect(environment[key] == home.path) }
        for key in ["XCSLOT_HOME", "PERCOLATOR_TERMINAL_SHELL", "PERCOLATOR_FULL_DISK_ACCESS_PROBE"] {
            #expect(environment[key]?.hasPrefix(home.path + "/") == true, "\(key)")
        }
        #expect(FileManager.default.isExecutableFile(atPath: home.appending(path: "claude-stub").path))
    }

    /// Pairs from `link` through `HostsStore.addHost(link:)` with throwaway storage (as the iOS app under `-UITesting`)
    /// and returns the host's summary once connected.
    @MainActor
    static func pairAsTheApp(link: PairingLink, in directory: URL) async throws -> HostSummary {
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: directory.appending(path: "hosts-\(UUID().uuidString.prefix(6)).json"), secrets: secrets)
        let hosts = HostsStore(registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "UI test", clientKind: .test)
        let connection = try hosts.addHost(link: link)
        await waitUntil {
            if case .connected(let sessions) = connection.summary { return sessions > 0 }
            return false
        }
        let summary = connection.summary
        await hosts.stopAll()
        return summary
    }
}

/// A loopback port held by a listening socket until `close()`.
private final class HeldPort: Sendable {
    let port: UInt16
    private let descriptor: Int32

    init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 1) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard ok else {
            Darwin.close(descriptor)
            throw POSIXError(.EADDRINUSE)
        }
        self.descriptor = descriptor
        port = UInt16(bigEndian: address.sin_port)
    }

    func close() { Darwin.close(descriptor) }
}

/// Hands out the scripted ports, then free ones.
private final class PortScript: Sendable {
    private let ports: Locked<[UInt16]>

    init(_ ports: [UInt16]) { self.ports = Locked(ports) }

    func next() -> UInt16 {
        ports.withLock { $0.isEmpty ? nil : $0.removeFirst() } ?? FixtureFleet.freeLoopbackPort()
    }
}
