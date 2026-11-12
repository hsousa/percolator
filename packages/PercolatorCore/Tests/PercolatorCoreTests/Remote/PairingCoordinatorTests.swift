import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

private actor EventLog {
    private(set) var events: [Event] = []
    func add(_ event: Event) { events.append(event) }
    var results: [PairingResult] {
        events.compactMap { if case .pairingResult(let result) = $0 { result } else { nil } }
    }
    var requests: [PairingInfo] {
        events.compactMap { if case .pairingRequested(let info) = $0 { info } else { nil } }
    }
}

@Suite(.timeLimit(.minutes(1))) struct PairingCoordinatorTests {
    private struct Fixture {
        let temp: TempDir
        let clock = ManualClock()
        let log = EventLog()
        let store: DeviceStore
        let coordinator: PairingCoordinator

        /// The log once every queued notice has been delivered.
        var logged: EventLog {
            get async {
                await coordinator.drainNotices()
                return log
            }
        }

        init() async throws {
            temp = try TempDir()
            store = DeviceStore(file: temp.url.appending(path: "remote/devices.json"))
            await store.load()
            let log = log
            coordinator = PairingCoordinator(notify: { await log.add($0) }, deviceStore: store, clock: clock)
        }
    }

    private let hash = Data(repeating: 3, count: 32)
    private func key(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }
    private func first(_ stream: AsyncStream<PairingOutcome>) async -> PairingOutcome? {
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    }

    @Test func approveStoresTheDeviceAndResolvesTheWaiter() async throws {
        let f = try await Fixture()
        let (info, outcome) = try await f.coordinator.request(deviceName: "  iPhone ", key: key(1), handshakeHash: hash)
        #expect(info.code == PairingCode.code(handshakeHash: hash))
        #expect(info.deviceName == "iPhone")
        #expect(await f.coordinator.pending == info)
        #expect(await f.logged.requests == [info])

        let (approved, device) = try await f.coordinator.approve(id: info.id)
        #expect(approved == info)
        #expect(device.name == "iPhone")
        #expect(await f.store.device(forKey: key(1)) == device)
        #expect(await first(outcome) == .approved)
        #expect(await f.coordinator.pending == nil)
        #expect(await f.logged.results == [PairingResult(id: info.id, outcome: .approved)])
    }

    /// #433: the kind the device said hello as is stored with it on approval.
    @Test func approveStoresTheDevicesKind() async throws {
        let f = try await Fixture()
        let (info, _) = try await f.coordinator.request(deviceName: "iPhone", key: key(1), handshakeHash: hash, kind: .ios)
        let (_, device) = try await f.coordinator.approve(id: info.id)
        #expect(device.kind == .ios)
        #expect(await f.store.device(forKey: key(1))?.kind == .ios)
    }

    /// The name in the pairing prompt is cleaned of control and bidi characters; nothing left is "Device".
    @Test func requestSanitisesTheDeviceName() async throws {
        let f = try await Fixture()
        let hostile = "\u{202E}enohPi\u{202C} \u{2066}x\u{2069}\u{200E}\u{200F}\u{0007}\u{0085}\u{001B}[31m\n"
        let (info, _) = try await f.coordinator.request(deviceName: hostile, key: key(1), handshakeHash: hash)
        #expect(info.deviceName == "enohPi x[31m")
        let (_, device) = try await f.coordinator.approve(id: info.id)
        #expect(device.name == "enohPi x[31m")

        let (blank, _) = try await f.coordinator.request(deviceName: " \u{202E}\u{0000}\u{009F}\u{2068} ", key: key(2), handshakeHash: hash)
        #expect(blank.deviceName == "Device")
    }

    @Test func deviceNameSanitising() {
        #expect(DeviceName.sanitized("  iPad  ") == "iPad")
        #expect(DeviceName.sanitized("") == "Device")
        #expect(DeviceName.sanitized("a\u{202A}b\u{202B}c\u{202D}d\u{2067}e") == "abcde")
        #expect(DeviceName.sanitized("tab\there") == "tabhere")
        #expect(DeviceName.sanitized(String(repeating: "é", count: 150)) == String(repeating: "é", count: 100))
        // Ordinary non-Latin names are kept.
        #expect(DeviceName.sanitized("هاتف ١") == "هاتف ١")
    }

    @Test func denyResolvesTheWaiterAndStoresNothing() async throws {
        let f = try await Fixture()
        let (info, outcome) = try await f.coordinator.request(deviceName: nil, key: key(1), handshakeHash: hash)
        #expect(info.deviceName == nil)
        #expect(try await f.coordinator.deny(id: info.id) == info)
        #expect(await first(outcome) == .denied)
        #expect(await f.store.all().isEmpty)
        #expect(await f.logged.results == [PairingResult(id: info.id, outcome: .denied)])
        await #expect(throws: ProtocolError.self) { try await f.coordinator.deny(id: info.id) }
    }

    @Test func timeoutExpiresTheRequestAndFreesTheSlot() async throws {
        let f = try await Fixture()
        let (info, outcome) = try await f.coordinator.request(deviceName: "x", key: key(1), handshakeHash: hash)
        await f.clock.waitForSleepers()
        f.clock.advance(by: .seconds(119))
        #expect(await f.coordinator.pending == info)
        f.clock.advance(by: .seconds(1))
        #expect(await first(outcome) == .expired)
        #expect(await f.coordinator.pending == nil)
        #expect(await f.logged.results == [PairingResult(id: info.id, outcome: .expired)])
        // The slot is free again.
        _ = try await f.coordinator.request(deviceName: "y", key: key(2), handshakeHash: hash)
    }

    @Test func approveAfterExpiryIsNotFoundAndStoresNothing() async throws {
        let f = try await Fixture()
        let (info, outcome) = try await f.coordinator.request(deviceName: "x", key: key(1), handshakeHash: hash)
        await f.clock.waitForSleepers()
        f.clock.advance(by: .seconds(120))
        #expect(await first(outcome) == .expired)
        await #expect(throws: ProtocolError.self) { try await f.coordinator.approve(id: info.id) }
        #expect(await f.store.all().isEmpty)
    }

    @Test func secondRequestWhilePendingIsBusyEvenForTheSameKey() async throws {
        let f = try await Fixture()
        let (info, _) = try await f.coordinator.request(deviceName: "x", key: key(1), handshakeHash: hash)
        for byte: UInt8 in [1, 2] {
            do {
                _ = try await f.coordinator.request(deviceName: "x", key: key(byte), handshakeHash: hash)
                Issue.record("expected pairingBusy")
            } catch let error as ProtocolError {
                #expect(error.code == .pairingBusy)
            }
        }
        #expect(await f.coordinator.pending == info)
        #expect(await f.logged.requests == [info])
    }

    @Test func requestAfterResolutionWorks() async throws {
        let f = try await Fixture()
        let (one, _) = try await f.coordinator.request(deviceName: "a", key: key(1), handshakeHash: hash)
        _ = try await f.coordinator.approve(id: one.id)
        let (two, outcome) = try await f.coordinator.request(deviceName: "b", key: key(2), handshakeHash: hash)
        #expect(two.id != one.id)
        try await f.coordinator.deny(id: two.id)
        #expect(await first(outcome) == .denied)
    }

    @Test func staleOrUnknownIDIsNotFoundAndLeavesThePendingOneAlone() async throws {
        let f = try await Fixture()
        let (info, _) = try await f.coordinator.request(deviceName: "a", key: key(1), handshakeHash: hash)
        for id in ["nope", ""] {
            do { _ = try await f.coordinator.approve(id: id); Issue.record("expected notFound") } catch let error as ProtocolError {
                #expect(error.code == .notFound)
            }
            await #expect(throws: ProtocolError.self) { try await f.coordinator.deny(id: id) }
        }
        #expect(await f.coordinator.pending == info)
        #expect(await f.logged.results.isEmpty)
    }

    @Test func connectionGoneFreesTheSlotAndTellsLocalClientsItExpired() async throws {
        let f = try await Fixture()
        let (info, outcome) = try await f.coordinator.request(deviceName: "a", key: key(1), handshakeHash: hash)
        await f.coordinator.connectionGone(id: "other")
        #expect(await f.coordinator.pending == info)
        await f.coordinator.connectionGone(id: info.id)
        #expect(await f.coordinator.pending == nil)
        #expect(await f.logged.results == [PairingResult(id: info.id, outcome: .expired)])
        #expect(await first(outcome) == nil)   // the waiter's stream just ends
        await f.coordinator.connectionGone(id: info.id)   // harmless twice
        #expect(await f.logged.results.count == 1)
        _ = try await f.coordinator.request(deviceName: "b", key: key(1), handshakeHash: hash)
    }

    @Test func approvingAnAlreadyPairedKeyFailsAndTheWaiterIsDenied() async throws {
        let f = try await Fixture()
        _ = try await f.store.add(name: "old", key: key(1))
        let (info, outcome) = try await f.coordinator.request(deviceName: "again", key: key(1), handshakeHash: hash)
        await #expect(throws: ProtocolError.self) { try await f.coordinator.approve(id: info.id) }
        #expect(await first(outcome) == .denied)
        #expect(await f.coordinator.pending == nil)
        #expect(await f.store.all().count == 1)
    }

    @Test func resolvingCancelsTheTimeout() async throws {
        let f = try await Fixture()
        let (info, outcome) = try await f.coordinator.request(deviceName: "a", key: key(1), handshakeHash: hash)
        await f.clock.waitForSleepers()
        try await f.coordinator.deny(id: info.id)
        #expect(await first(outcome) == .denied)
        f.clock.advance(by: .seconds(500))
        #expect(await f.logged.results.count == 1)
    }

    // MARK: ordering, slow notify, shutdown

    /// A notify that parks on the first event until released, recording everything it sees.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [Event] = []
        private var release: CheckedContinuation<Void, Never>?
        private var opened = false
        func record(_ event: Event) { lock.withLock { seen.append(event) } }
        var events: [Event] { lock.withLock { seen } }
        func park() async {
            await withCheckedContinuation { continuation in
                let resume = lock.withLock { () -> Bool in
                    if opened { return true }
                    release = continuation
                    return false
                }
                if resume { continuation.resume() }
            }
        }
        func open() {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                opened = true
                defer { release = nil }
                return release
            }
            waiting?.resume()
        }
    }

    @Test func requestedIsDeliveredBeforeAResultEvenWhenNotifySuspends() async throws {
        let gate = Gate()
        let temp = try TempDir()
        let store = DeviceStore(file: temp.url.appending(path: "remote/devices.json"))
        let coordinator = PairingCoordinator(notify: { event in
            let first = gate.events.isEmpty
            gate.record(event)
            if first { await gate.park() }
        }, deviceStore: store, clock: ManualClock())
        let (info, outcome) = try await coordinator.request(deviceName: "a", key: key(1), handshakeHash: hash)
        try await coordinator.deny(id: info.id)   // while the first notify is still suspended
        #expect(await first(outcome) == .denied)
        gate.open()
        await coordinator.drainNotices()
        #expect(gate.events == [.pairingRequested(info), .pairingResult(PairingResult(id: info.id, outcome: .denied))])
    }

    @Test func connectionGoneAfterRequestStaysOrdered() async throws {
        let gate = Gate()
        let temp = try TempDir()
        let store = DeviceStore(file: temp.url.appending(path: "remote/devices.json"))
        let coordinator = PairingCoordinator(notify: { event in
            let first = gate.events.isEmpty
            gate.record(event)
            if first { await gate.park() }
        }, deviceStore: store, clock: ManualClock())
        let (info, _) = try await coordinator.request(deviceName: "a", key: key(1), handshakeHash: hash)
        await coordinator.connectionGone(id: info.id)
        gate.open()
        await coordinator.drainNotices()
        #expect(gate.events == [.pairingRequested(info), .pairingResult(PairingResult(id: info.id, outcome: .expired))])
    }

    @Test func aNotifyThatNeverReturnsDoesNotDelayTheWaiter() async throws {
        let temp = try TempDir()
        let store = DeviceStore(file: temp.url.appending(path: "remote/devices.json"))
        await store.load()
        let coordinator = PairingCoordinator(notify: { _ in
            try? await Task.sleep(for: .seconds(3600))
        }, deviceStore: store, clock: ManualClock())
        let (info, outcome) = try await coordinator.request(deviceName: "a", key: key(1), handshakeHash: hash)
        _ = try await coordinator.approve(id: info.id)
        #expect(await first(outcome) == .approved)
        let (two, outcome2) = try await coordinator.request(deviceName: "b", key: key(2), handshakeHash: hash)
        try await coordinator.deny(id: two.id)
        #expect(await first(outcome2) == .denied)
    }

    @Test func shutdownFinishesThePendingWaiterAndCancelsTheTimer() async throws {
        let f = try await Fixture()
        let (info, outcome) = try await f.coordinator.request(deviceName: "a", key: key(1), handshakeHash: hash)
        await f.clock.waitForSleepers()
        await f.coordinator.shutdown()
        #expect(await first(outcome) == nil)
        #expect(await f.coordinator.pending == nil)
        // The timer was cancelled: no sleeper left.
        for _ in 0..<100 where f.clock.sleeperCount > 0 { await Task.yield() }
        #expect(f.clock.sleeperCount == 0)
        await #expect(throws: ProtocolError.self) { try await f.coordinator.request(deviceName: "b", key: key(2), handshakeHash: hash) }
        await f.coordinator.shutdown()   // idempotent
        _ = info
    }

    @Test func droppingTheCoordinatorFinishesThePendingWaiter() async throws {
        let temp = try TempDir()
        let store = DeviceStore(file: temp.url.appending(path: "remote/devices.json"))
        var coordinator: PairingCoordinator? = PairingCoordinator(notify: { _ in }, deviceStore: store, clock: ManualClock())
        let (_, outcome) = try await coordinator!.request(deviceName: "a", key: key(1), handshakeHash: hash)
        coordinator = nil
        #expect(await first(outcome) == nil)
    }
}
