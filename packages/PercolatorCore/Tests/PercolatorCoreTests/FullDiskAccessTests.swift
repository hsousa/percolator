import Foundation
import Synchronization
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorCore

/// A probe answer a test flips between hellos (`Mutex` is noncopyable, so it can't be an optional parameter).
private final class Flag: Sendable {
    private let state: Mutex<Bool>

    init(_ value: Bool) { state = Mutex(value) }

    var value: Bool { state.withLock { $0 } }

    func set(_ value: Bool) { state.withLock { $0 = value } }
}

/// Full Disk Access reporting (#243): the probe, the hello/`host.checkAccess` re-check, and `host.access` only on change.
@Suite(.timeLimit(.minutes(1))) struct FullDiskAccessTests {
    private static let tccPath = "/home/u/Library/Application Support/com.apple.TCC/TCC.db"

    private static func hello() -> Request {
        .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))
    }

    /// A handler whose probe answers `flag`; `flag` nil: no probe.
    private static func handler(_ f: ManagerFixture, flag: Flag?) -> RequestHandler {
        RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            fullDiskAccess: flag.map { flag in FullDiskAccessProbe { flag.value } }
        )
    }

    private static func welcomeAccess(_ response: Response) -> Bool?? {
        guard case let .welcome(welcome) = response else { return nil }
        return .some(welcome.snapshot.fullDiskAccess)
    }

    /// The `host.access` values published so far on `events`: a sentinel event is published and read up to.
    private static func hostAccessValues(
        _ events: inout AsyncStream<SequencedEvent>.AsyncIterator, hub: EventHub
    ) async -> [Bool] {
        let sentinel = hub.publish(.slashCommandsUpdated(provider: .claude, names: ["fda-sentinel"]))
        var values: [Bool] = []
        while let sequenced = await events.next() {
            if sequenced.seq == sentinel.seq { break }
            if case let .hostAccessUpdated(access) = sequenced.event { values.append(access.fullDiskAccess) }
        }
        return values
    }

    @Test func probePathHonorsTheOverrideOnlyInDebug() {
        let override = ["PERCOLATOR_FULL_DISK_ACCESS_PROBE": "/tmp/probe-file"]
        #expect(FullDiskAccessProbe.probePath(environment: override, debug: false, home: "/home/u") == Self.tccPath)
        #expect(FullDiskAccessProbe.probePath(environment: override, debug: true, home: "/home/u") == "/tmp/probe-file")
        #expect(FullDiskAccessProbe.probePath(environment: [:], debug: true, home: "/home/u") == Self.tccPath)
        #expect(FullDiskAccessProbe.probePath(environment: ["PERCOLATOR_FULL_DISK_ACCESS_PROBE": ""], debug: true, home: "/home/u") == Self.tccPath)
    }

    @Test func systemProbesTheOverrideFile() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "probe")
        try Data("x".utf8).write(to: file)
        let probe = FullDiskAccessProbe.system(environment: ["PERCOLATOR_FULL_DISK_ACCESS_PROBE": file.path], debug: true, home: "/nonexistent")
        #expect(probe.check())
        let ignored = FullDiskAccessProbe.system(environment: ["PERCOLATOR_FULL_DISK_ACCESS_PROBE": file.path], debug: false, home: "/nonexistent")
        #expect(!ignored.check())
    }

    @Test func canOpenIsTrueOnlyForAReadableFile() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "readable")
        try Data("x".utf8).write(to: file)
        #expect(FullDiskAccessProbe.canOpen(file.path))

        let locked = temp.url.appending(path: "locked")
        try Data("x".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path) }
        #expect(!FullDiskAccessProbe.canOpen(locked.path))

        #expect(!FullDiskAccessProbe.canOpen(temp.url.appending(path: "missing").path))
    }

    @Test(.timeLimit(.minutes(1)))
    func aHelloReProbesAndPublishesTheChangeOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let flag = Flag(false)
        let handler = Self.handler(f, flag: flag)
        var events = f.hub.subscribe().makeAsyncIterator()

        #expect(Self.welcomeAccess(await handler.handle(Self.hello())) == .some(false))
        flag.set(true)
        #expect(Self.welcomeAccess(await handler.handle(Self.hello())) == .some(true))
        // The first hello moved nil to false (a change), the second false to true: two events, one per change.
        #expect(await Self.hostAccessValues(&events, hub: f.hub) == [false, true])
    }

    @Test(.timeLimit(.minutes(1)))
    func aHelloWithAnUnchangedValuePublishesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await f.store.restoreFullDiskAccess(true)
        let handler = Self.handler(f, flag: Flag(true))
        var events = f.hub.subscribe().makeAsyncIterator()

        #expect(Self.welcomeAccess(await handler.handle(Self.hello())) == .some(true))
        #expect(Self.welcomeAccess(await handler.handle(Self.hello())) == .some(true))
        #expect(await Self.hostAccessValues(&events, hub: f.hub).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func checkAccessAnswersTheCurrentProbeAndPublishesOnChangeOnly() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await f.store.restoreFullDiskAccess(false)
        let flag = Flag(false)
        let handler = Self.handler(f, flag: flag)
        var events = f.hub.subscribe().makeAsyncIterator()

        guard case let .hostAccess(first) = await handler.handle(.hostCheckAccess) else {
            Issue.record("expected hostAccess")
            return
        }
        #expect(!first.fullDiskAccess)
        flag.set(true)
        guard case let .hostAccess(second) = await handler.handle(.hostCheckAccess) else {
            Issue.record("expected hostAccess")
            return
        }
        #expect(second.fullDiskAccess)
        guard case let .hostAccess(third) = await handler.handle(.hostCheckAccess) else {
            Issue.record("expected hostAccess")
            return
        }
        #expect(third.fullDiskAccess)
        #expect(await f.store.fullDiskAccess == true)
        #expect(await Self.hostAccessValues(&events, hub: f.hub) == [true])
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutAProbeTheSnapshotHasNoValueAndCheckAccessIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let handler = Self.handler(f, flag: nil)
        var events = f.hub.subscribe().makeAsyncIterator()

        #expect(Self.welcomeAccess(await handler.handle(Self.hello())) == .some(nil))
        guard case let .failure(error) = await handler.handle(.hostCheckAccess) else {
            Issue.record("expected failure")
            return
        }
        #expect(error.code == .invalidRequest)
        #expect(await Self.hostAccessValues(&events, hub: f.hub).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func restoringSeedsTheSnapshotWithoutAnEvent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        var events = f.hub.subscribe().makeAsyncIterator()

        await f.store.restoreFullDiskAccess(true)
        #expect(await f.store.snapshot.fullDiskAccess == true)
        #expect(await Self.hostAccessValues(&events, hub: f.hub).isEmpty)
    }

    /// The seed in `start` is what the first hello compares against: without it the hello would see a change and publish.
    @Test(.timeLimit(.minutes(1)))
    func startSeedsTheProbeValueSilentlyBeforeTheFirstHello() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { ["PATH": "/nonexistent", "HOME": temp.url.path] },
            fullDiskAccess: FullDiskAccessProbe { true }
        )
        var events = daemon.hub.subscribe().makeAsyncIterator()
        try await daemon.start()
        #expect(await daemon.manager.store.fullDiskAccess == true)
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        #expect(welcome.snapshot.fullDiskAccess == true)
        #expect(await Self.hostAccessValues(&events, hub: daemon.hub).isEmpty)
        await client.close()
        await daemon.stop()
    }

    @Test func hostAccessIsNotLocalOnly() {
        #expect(!DaemonServer.isLocalOnly(.hostAccessUpdated(HostAccess(fullDiskAccess: true))))
    }
}
