import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #806: the store mirrors the volumes below `disk.lowSpace` (Welcome, then `disk.lowSpaceState`) and hands each one-shot
/// `disk.lowSpace` report to every `lowSpaceReports()` stream.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreLowSpaceTests {
    static let low = DiskLowVolume(volumePath: "/", freeBytes: 10, thresholdBytes: 50)
    static let report = DiskLowSpace(volumePath: "/", freeBytes: 10, thresholdBytes: 50, freedBytes: 5, trashedSlots: 1, stillLow: true)

    private static func welcome(_ volumes: [DiskLowVolume]) throws -> Welcome {
        let welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(projects: [], sessions: [], lowSpaceVolumes: volumes), seq: 0)
        return try JSONDecoder().decode(Welcome.self, from: JSONEncoder().encode(welcome))
    }

    private func connected(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func theWelcomeSeedsTheListAndAnEventReplacesIt() async throws {
        let link = ScriptedLink(welcome: try Self.welcome([Self.low]))
        let store = await connected(link)
        #expect(store.lowSpaceVolumes == [Self.low])
        let other = DiskLowVolume(volumePath: "/Volumes/Build", freeBytes: 1, thresholdBytes: 2)
        link.emit(1, .diskLowSpaceState(DiskLowSpaceState(volumes: [Self.low, other])))
        await waitUntil { store.lowSpaceVolumes.count == 2 }
        link.emit(2, .diskLowSpaceState(DiskLowSpaceState(volumes: [])))
        await waitUntil { store.lowSpaceVolumes.isEmpty }
        await store.stop()
    }

    @Test func aReconnectTakesTheNewWelcomesList() async throws {
        let first = ScriptedLink(welcome: try Self.welcome([Self.low]))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(ScriptedLink(welcome: try Self.welcome([])))
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.lowSpaceVolumes == [Self.low])
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lowSpaceVolumes.isEmpty }
        #expect(store.lowSpaceVolumes.isEmpty, "an older daemon (or one above again) lists none")
        await store.stop()
    }

    @Test func aReportReachesEveryStreamAndIsNeverKept() async throws {
        let link = ScriptedLink(welcome: try Self.welcome([]))
        let store = await connected(link)
        var first = store.lowSpaceReports().makeAsyncIterator()
        var second = store.lowSpaceReports().makeAsyncIterator()
        link.emit(1, .diskLowSpace(Self.report))
        #expect(await first.next() == Self.report)
        #expect(await second.next() == Self.report)
        #expect(store.lowSpaceVolumes.isEmpty, "a report is no state")
        var late = store.lowSpaceReports().makeAsyncIterator()
        let next = DiskLowSpace(volumePath: "/", freeBytes: 1, thresholdBytes: 50, freedBytes: 0, trashedSlots: 0, stillLow: true)
        link.emit(2, .diskLowSpace(next))
        #expect(await late.next() == next, "a later stream sees only later reports")
        await store.stop()
    }

    /// `simulator.highCPU` (#1573) is one-shot the same way.
    @Test func aHighCPUReportReachesEveryStream() async throws {
        let link = ScriptedLink(welcome: try Self.welcome([]))
        let store = await connected(link)
        let report = SimulatorHighCPU(simulator: BootedSimulator(udid: "U", name: "n", outside: true, reason: .outside), cores: 8)
        var first = store.simulatorHighCPUReports().makeAsyncIterator()
        var second = store.simulatorHighCPUReports().makeAsyncIterator()
        link.emit(1, .simulatorHighCPU(report))
        #expect(await first.next() == report)
        #expect(await second.next() == report)
        await store.stop()
    }

    @Test func anEndedStreamIsDropped() async throws {
        let store = await connected(ScriptedLink(welcome: try Self.welcome([])))
        let task = Task { for await _ in store.lowSpaceReports() {} }
        #expect(await waitFor { store.lowSpaceReportStreamCount == 1 })
        task.cancel()
        await task.value
        #expect(await waitFor { store.lowSpaceReportStreamCount == 0 })
        await store.stop()
    }
}
