import Foundation
import Synchronization
import PercolatorProtocol
import Testing
@testable import PercolatorCore

private actor Notices {
    private(set) var events: [Event] = []
    func add(_ event: Event) { events.append(event) }
}

private final class DateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var date: Date { lock.withLock { value } }
    func advance(by seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

/// Parks a redemption right before the device is added, until `release()`.
private struct ParkGate: Sendable {
    private let arrivedStream: AsyncStream<Void>, arrivedSink: AsyncStream<Void>.Continuation
    private let releaseStream: AsyncStream<Void>, releaseSink: AsyncStream<Void>.Continuation
    init() {
        (arrivedStream, arrivedSink) = AsyncStream.makeStream()
        (releaseStream, releaseSink) = AsyncStream.makeStream()
    }
    var hook: @Sendable () async -> Void {
        let arrived = arrivedSink, release = releaseStream
        return {
            arrived.yield(())
            var iterator = release.makeAsyncIterator()
            _ = await iterator.next()
        }
    }
    func parked() async { var iterator = arrivedStream.makeAsyncIterator(); _ = await iterator.next() }
    func release() { releaseSink.yield(()) }
}

@Suite(.timeLimit(.minutes(1))) struct InvitationCoordinatorTests {
    private static let hostKey = Data((0..<32).map { UInt8($0) })
    private static let start = Date(timeIntervalSince1970: 1_800_000_000.75)

    private struct Fixture {
        let temp: TempDir
        let clock = ManualClock()
        let notices = Notices()
        let time = DateBox(InvitationCoordinatorTests.start)
        let store: DeviceStore
        let coordinator: InvitationCoordinator

        init(hostName: String = "Mac", storeFile: URL? = nil, gate: ParkGate? = nil,
             naming: (@Sendable () -> String)? = nil) async throws {
            temp = try TempDir()
            store = DeviceStore(file: storeFile ?? temp.url.appending(path: "remote/devices.json"))
            await store.load()
            let notices = notices, time = time
            var hook: @Sendable () async -> Void = { @Sendable in }
            if let gate { hook = gate.hook }
            coordinator = InvitationCoordinator(
                hostKey: InvitationCoordinatorTests.hostKey, hostName: naming ?? { hostName }, scheme: PairingLink.releaseScheme,
                notify: { await notices.add($0) }, deviceStore: store, clock: clock, now: { time.date },
                beforeAdd: hook
            )
        }

        var events: [Event] {
            get async {
                await coordinator.drainNotices()
                return await notices.events
            }
        }

        /// Waits until exactly `count` timers sleep on the clock.
        func settleTimers(_ count: Int) async {
            if count > 0 { await clock.waitForSleepers(count) }
            while clock.sleeperCount != count { await Task.yield() }
        }
    }

    private let urls = ["ws://192.168.1.2:7420"]
    private func key(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }
    private func hash(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }

    private func proof(for invitation: Invitation, hash: Data) throws -> InvitationProof {
        let link = try PairingLink.parse(invitation.link)
        return InvitationProof(
            id: InvitationProofs.id(token: link.token), proof: InvitationProofs.proof(token: link.token, handshakeHash: hash)
        )
    }

    private func code(_ body: () async throws -> some Any) async -> ProtocolError.Code? {
        do { _ = try await body(); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
    }

    private func created(_ c: InvitationCoordinator) async throws -> Invitation { try await c.create(urls: urls) }

    private func result(_ id: String, _ outcome: InvitationOutcome, _ device: Device? = nil) -> Event {
        .invitationResult(InvitationResult(id: id, outcome: outcome, device: device))
    }

    /// #974: a rename reaches the next link.
    @Test func eachLinkCarriesTheNameAsItIsThen() async throws {
        let name = Mutex("Studio")
        let f = try await Fixture(naming: { name.withLock { $0 } })
        #expect(try PairingLink.parse(await created(f.coordinator).link).hostName == "Studio")
        name.withLock { $0 = "Renamed" }
        #expect(try PairingLink.parse(await created(f.coordinator).link).hostName == "Renamed")
    }

    /// #974: a name that would push the link past its limit is left out (the welcome brings it); pairing never fails
    /// for it.
    @Test func aNameTooLongForTheLinkIsLeftOut() async throws {
        let name = String(repeating: "\u{1F600}", count: 100)
        let f = try await Fixture(hostName: name)
        let long = (1...PairingLink.maxURLs).map { "ws://\(String(repeating: "a", count: 63)).\(String(repeating: "b", count: 50)).example:\(7000 + $0)" }
        let link = try PairingLink.parse(await f.coordinator.create(urls: long).link)
        #expect(link.urls == long)
        #expect(link.hostName == nil)
    }

    @Test func createReturnsAParseableLinkWithHostKeyAndUrls() async throws {
        let f = try await Fixture(hostName: "Ma\u{202E}c")
        let invitation = try await f.coordinator.create(urls: urls)
        let link = try PairingLink.parse(invitation.link)
        #expect(link.hostKey == Self.hostKey)
        #expect(link.urls == urls)
        #expect(link.hostName == DeviceName.sanitized("Ma\u{202E}c"))
        #expect(!(link.hostName ?? "").contains("\u{202E}"))
        let expires = Date(timeIntervalSince1970: 1_800_000_300)
        #expect(invitation.expiresAt == expires)
        #expect(link.expiresAt == expires)
        #expect(invitation.id == InvitationProofs.id(token: link.token))
        #expect(invitation.hostKey == Self.hostKey.base64URL)
        #expect(invitation.urls == urls)
        #expect(await f.coordinator.open == invitation)
    }

    @Test func redeemWithAValidProofAddsTheDeviceAndPublishesPaired() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        let device = try await f.coordinator.redeem(
            proof(for: invitation, hash: hash(1)), handshakeHash: hash(1), deviceName: "Pho\u{202E}ne", key: key(7)
        )
        #expect(device.name == DeviceName.sanitized("Pho\u{202E}ne"))
        #expect(await f.store.device(forKey: key(7)) == device)
        #expect(await f.events == [result(invitation.id, .paired, device)])
        #expect(await f.coordinator.open == nil)
    }

    @Test func aSecondRedemptionOfTheSameInvitationFailsUsed() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        _ = try await f.coordinator.redeem(
            proof(for: invitation, hash: hash(1)), handshakeHash: hash(1), deviceName: "A", key: key(1)
        )
        let second = try proof(for: invitation, hash: hash(2))
        let c = f.coordinator
        let code = await code { try await c.redeem(second, handshakeHash: hash(2), deviceName: "B", key: key(2)) }
        #expect(code == .invitationUsed)
        #expect(await f.store.all().count == 1)
        #expect(await f.events.count == 1)
    }

    @Test func concurrentRedemptionsPairExactlyOne() async throws {
        let gate = ParkGate()
        let f = try await Fixture(gate: gate)
        let invitation = try await created(f.coordinator)
        let p1 = try proof(for: invitation, hash: hash(1)), p2 = try proof(for: invitation, hash: hash(2))
        let c = f.coordinator
        let first = Task { try await c.redeem(p1, handshakeHash: hash(1), deviceName: "A", key: key(1)) }
        await gate.parked()
        // The second one starts while the first is parked in the store.
        #expect(await code { try await c.redeem(p2, handshakeHash: hash(2), deviceName: "B", key: key(2)) } == .invitationUsed)
        gate.release()
        let device = try await first.value
        #expect(await f.store.all() == [device])
        #expect(await f.events == [result(invitation.id, .paired, device)])
    }

    /// A parked redemption: spent, suspended in the store; returns its task and the gate.
    private func parked(_ f: Fixture, _ gate: ParkGate, _ invitation: Invitation) async throws -> Task<Device, any Error> {
        let p = try proof(for: invitation, hash: hash(1))
        let c = f.coordinator
        let task = Task { try await c.redeem(p, handshakeHash: hash(1), deviceName: "A", key: key(1)) }
        await gate.parked()
        return task
    }

    @Test func shutdownWhileRedeemingStillDeliversPaired() async throws {
        let gate = ParkGate()
        let f = try await Fixture(gate: gate)
        let invitation = try await created(f.coordinator)
        let task = try await parked(f, gate, invitation)
        await f.coordinator.shutdown()
        gate.release()
        let device = try await task.value
        await f.coordinator.finished()
        #expect(await f.notices.events == [result(invitation.id, .paired, device)])
        #expect(await f.store.device(forKey: key(1)) == device)
        let p = try proof(for: invitation, hash: hash(2))
        let c = f.coordinator
        #expect(await code { try await c.redeem(p, handshakeHash: hash(2), deviceName: nil, key: key(2)) } == .invitationInvalid)
    }

    @Test func createWhileRedeemingKeepsBothResultsApart() async throws {
        let gate = ParkGate()
        let f = try await Fixture(gate: gate)
        let old = try await created(f.coordinator)
        let task = try await parked(f, gate, old)
        let new = try await created(f.coordinator)
        #expect(await f.coordinator.open == new)
        gate.release()
        let device = try await task.value
        #expect(await f.events == [result(old.id, .paired, device)])
        #expect(await f.coordinator.open == new)
    }

    @Test func cancellingTheSpentIdWhileRedeemingIsANoOp() async throws {
        let gate = ParkGate()
        let f = try await Fixture(gate: gate)
        let invitation = try await created(f.coordinator)
        let task = try await parked(f, gate, invitation)
        await f.coordinator.cancelOpen()
        let c = f.coordinator, id = invitation.id
        #expect(await code { try await c.cancel(id: id) } == .notFound)
        gate.release()
        let device = try await task.value
        #expect(await f.events == [result(invitation.id, .paired, device)])
    }

    @Test func expiryWhileRedeemingPublishesNothingForTheSpentId() async throws {
        let gate = ParkGate()
        let f = try await Fixture(gate: gate)
        let invitation = try await created(f.coordinator)
        await f.settleTimers(1)
        let task = try await parked(f, gate, invitation)
        await f.settleTimers(0)
        f.clock.advance(by: .seconds(300))
        gate.release()
        let device = try await task.value
        #expect(await f.events == [result(invitation.id, .paired, device)])
    }

    @Test func storeFailureWhileRedeemingAndShutdownPublishesOneCancelled() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        let gate = ParkGate()
        let f = try await Fixture(storeFile: file, gate: gate)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let invitation = try await created(f.coordinator)
        let task = try await parked(f, gate, invitation)
        await f.coordinator.shutdown()
        gate.release()
        #expect(await code { try await task.value } != nil)
        await f.coordinator.finished()
        #expect(await f.notices.events == [result(invitation.id, .cancelled)])
    }

    @Test func wrongProofIsInvalidAndLeavesTheInvitationOpen() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        let wrong = try proof(for: invitation, hash: hash(9))
        let c = f.coordinator
        #expect(await code { try await c.redeem(wrong, handshakeHash: hash(1), deviceName: nil, key: key(1)) } == .invitationInvalid)
        #expect(await f.coordinator.open == invitation)
        _ = try await f.coordinator.redeem(
            proof(for: invitation, hash: hash(1)), handshakeHash: hash(1), deviceName: nil, key: key(1)
        )
        #expect(await f.store.all().count == 1)
    }

    @Test func wrongIdIsInvalid() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        let good = try proof(for: invitation, hash: hash(1))
        let bad = InvitationProof(id: InvitationProofs.id(token: Data(repeating: 1, count: 16)), proof: good.proof)
        let c = f.coordinator
        #expect(await code { try await c.redeem(bad, handshakeHash: hash(1), deviceName: nil, key: key(1)) } == .invitationInvalid)
        #expect(await f.coordinator.open == invitation)
    }

    @Test func malformedProofStringIsInvalid() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        let c = f.coordinator
        for text in ["", "!!!", "AAAA"] {
            let bad = InvitationProof(id: invitation.id, proof: text)
            #expect(await code { try await c.redeem(bad, handshakeHash: hash(1), deviceName: nil, key: key(1)) } == .invitationInvalid)
        }
        #expect(await f.coordinator.open == invitation)
    }

    @Test func expiryOnTheClockEndsItAsExpired() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        await f.clock.waitForSleepers(1)
        f.clock.advance(by: .seconds(300))
        #expect(await pollUntil { await f.coordinator.open == nil })
        #expect(await f.events == [result(invitation.id, .expired)])
        #expect(await f.coordinator.open == nil)
        let p = try proof(for: invitation, hash: hash(1))
        let c = f.coordinator
        #expect(await code { try await c.redeem(p, handshakeHash: hash(1), deviceName: nil, key: key(1)) } == .invitationExpired)
    }

    @Test func notExpiredJustBefore() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        await f.clock.waitForSleepers(1)
        f.clock.advance(by: .seconds(299))
        #expect(await f.coordinator.open == invitation)
        _ = try await f.coordinator.redeem(
            proof(for: invitation, hash: hash(1)), handshakeHash: hash(1), deviceName: nil, key: key(1)
        )
        #expect(await f.events.count == 1)
    }

    @Test func createReplacesTheOpenOneAsCancelled() async throws {
        let f = try await Fixture()
        let first = try await created(f.coordinator)
        await f.clock.waitForSleepers(1)
        let second = try await created(f.coordinator)
        #expect(second.id != first.id)
        #expect(await f.events == [result(first.id, .cancelled)])
        let old = try proof(for: first, hash: hash(1))
        let c = f.coordinator
        #expect(await code { try await c.redeem(old, handshakeHash: hash(1), deviceName: nil, key: key(1)) } == .invitationInvalid)
        await f.settleTimers(1)
        f.clock.advance(by: .seconds(300))
        #expect(await pollUntil { await f.coordinator.open == nil })
        // The second one expires on its own; the first one's timer never published anything.
        #expect(await f.events == [result(first.id, .cancelled), result(second.id, .expired)])
    }

    @Test func aReplacementCanBeRedeemedAndLeavesNoLateNotice() async throws {
        let f = try await Fixture()
        _ = try await created(f.coordinator)
        let second = try await created(f.coordinator)
        _ = try await f.coordinator.redeem(
            proof(for: second, hash: hash(1)), handshakeHash: hash(1), deviceName: nil, key: key(1)
        )
        await f.settleTimers(0)
        f.clock.advance(by: .seconds(600))
        #expect(await f.events.count == 2)
    }

    @Test func aFailingCreateLeavesTheOpenOneUntouched() async throws {
        let f = try await Fixture()
        let first = try await created(f.coordinator)
        let c = f.coordinator
        #expect(await code { try await c.create(urls: []) } == .internalError)
        let tooMany = (0...PairingLink.maxURLs).map { "ws://10.0.0.\($0):1" }
        #expect(await code { try await c.create(urls: tooMany) } == .internalError)
        #expect(await f.coordinator.open == first)
        #expect(await f.events.isEmpty)
        await f.settleTimers(1)
        _ = try await f.coordinator.redeem(
            proof(for: first, hash: hash(1)), handshakeHash: hash(1), deviceName: nil, key: key(1)
        )
    }

    @Test func cancelEndsItAndANonOpenIdIsNotFound() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        try await f.coordinator.cancel(id: invitation.id)
        #expect(await f.events == [result(invitation.id, .cancelled)])
        #expect(await f.coordinator.open == nil)
        let c = f.coordinator
        #expect(await code { try await c.cancel(id: invitation.id) } == .notFound)
        #expect(await code { try await c.cancel(id: "nope") } == .notFound)
        await f.settleTimers(0)
        f.clock.advance(by: .seconds(300))
        #expect(await f.events.count == 1)
    }

    @Test func cancelOpenWithNothingOpenIsANoOp() async throws {
        let f = try await Fixture()
        await f.coordinator.cancelOpen()
        #expect(await f.events.isEmpty)
        let invitation = try await created(f.coordinator)
        await f.coordinator.cancelOpen()
        #expect(await f.events == [result(invitation.id, .cancelled)])
        // Still working afterwards.
        let next = try await created(f.coordinator)
        #expect(await f.coordinator.open == next)
    }

    @Test func shutdownCancelsTheOpenOneAndRefusesNewOnes() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        await f.coordinator.shutdown()
        await f.coordinator.finished()
        #expect(await f.notices.events == [result(invitation.id, .cancelled)])
        let c = f.coordinator
        #expect(await code { try await c.create(urls: urls) } == .internalError)
        await f.coordinator.cancelOpen()
        await f.coordinator.shutdown()
        #expect(await f.notices.events.count == 1)
        #expect(await f.coordinator.open == nil)
    }

    @Test func tombstonesAreBoundedAndAgeOut() async throws {
        let f = try await Fixture()
        var proofs: [InvitationProof] = []
        for index in 0..<17 {
            let invitation = try await created(f.coordinator)
            let p = try proof(for: invitation, hash: hash(1))
            _ = try await f.coordinator.redeem(p, handshakeHash: hash(1), deviceName: nil, key: key(UInt8(index + 1)))
            proofs.append(p)
        }
        let c = f.coordinator
        let first = proofs[0], last = proofs[16]
        #expect(await code { try await c.redeem(first, handshakeHash: hash(1), deviceName: nil, key: key(99)) } == .invitationInvalid)
        #expect(await code { try await c.redeem(last, handshakeHash: hash(1), deviceName: nil, key: key(99)) } == .invitationUsed)
        f.time.advance(by: 3601)
        #expect(await code { try await c.redeem(last, handshakeHash: hash(1), deviceName: nil, key: key(99)) } == .invitationInvalid)
    }

    @Test func deviceStoreFailureSpendsTheInvitationAndPublishesCancelled() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        let f = try await Fixture(storeFile: file)
        // A directory where the file goes makes the atomic replace fail.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let invitation = try await created(f.coordinator)
        let p = try proof(for: invitation, hash: hash(1))
        let c = f.coordinator
        #expect(await code { try await c.redeem(p, handshakeHash: hash(1), deviceName: "A", key: key(1)) } != nil)
        #expect(await f.events == [result(invitation.id, .cancelled)])
        #expect(await code { try await c.redeem(p, handshakeHash: hash(1), deviceName: "A", key: key(1)) } == .invitationUsed)
        #expect(await f.events.count == 1)
        #expect(await f.coordinator.open == nil)
    }

    // MARK: PSK lookup (#176)

    private func idBytes(_ invitation: Invitation) throws -> Data {
        InvitationProofs.idBytes(token: try PairingLink.parse(invitation.link).token)
    }

    @Test func lookupAnswersTheOpenInvitationsPSKWithoutConsumingIt() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        let token = try PairingLink.parse(invitation.link).token
        let id = try idBytes(invitation)
        #expect(await f.coordinator.pskLookup(idBytes: id) == .psk(InvitationProofs.psk(token: token)))
        #expect(await f.coordinator.pskLookup(idBytes: id) == .psk(InvitationProofs.psk(token: token)))
        #expect(await f.coordinator.open == invitation)
        #expect(await f.events.isEmpty)
        _ = try await f.coordinator.redeem(proof(for: invitation, hash: hash(1)), handshakeHash: hash(1), deviceName: nil, key: key(1))
        #expect(await f.store.all().count == 1)
    }

    @Test func lookupRefusesAnEndedInvitationAsItEnded() async throws {
        let f = try await Fixture()
        let used = try await created(f.coordinator)
        _ = try await f.coordinator.redeem(proof(for: used, hash: hash(1)), handshakeHash: hash(1), deviceName: nil, key: key(1))
        #expect(await f.coordinator.pskLookup(idBytes: try idBytes(used)) == .refused(.used))

        let cancelled = try await created(f.coordinator)
        try await f.coordinator.cancel(id: cancelled.id)
        #expect(await f.coordinator.pskLookup(idBytes: try idBytes(cancelled)) == .refused(.invalid))

        let replaced = try await created(f.coordinator)
        let current = try await created(f.coordinator)
        #expect(await f.coordinator.pskLookup(idBytes: try idBytes(replaced)) == .refused(.invalid))
        guard case .psk = await f.coordinator.pskLookup(idBytes: try idBytes(current)) else {
            Issue.record("the open invitation wasn't answered")
            return
        }
        await f.settleTimers(1)
        f.clock.advance(by: .seconds(300))
        #expect(await pollUntil { await f.coordinator.open == nil })
        #expect(await f.coordinator.pskLookup(idBytes: try idBytes(current)) == .refused(.expired))
        // Tombstones age out like a redemption's refusal.
        f.time.advance(by: 3601)
        #expect(await f.coordinator.pskLookup(idBytes: try idBytes(current)) == .refused(.invalid))
        #expect(await f.coordinator.pskLookup(idBytes: try idBytes(used)) == .refused(.invalid))
    }

    @Test func lookupOfAnUnknownIdIsInvalid() async throws {
        let f = try await Fixture()
        #expect(await f.coordinator.pskLookup(idBytes: Data(count: 16)) == .refused(.invalid))
        _ = try await created(f.coordinator)
        #expect(await f.coordinator.pskLookup(idBytes: Data(count: 16)) == .refused(.invalid))
        #expect(await f.coordinator.pskLookup(idBytes: Data()) == .refused(.invalid))
    }

    @Test func lookupJudgesExpiryByTheServiceTimeBeforeTheTimerRuns() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        let id = try idBytes(invitation)
        // Created at …000.75, expiring at …300 (rounded down): the timer hasn't fired, the time has passed.
        f.time.advance(by: 299)
        guard case .psk = await f.coordinator.pskLookup(idBytes: id) else {
            Issue.record("refused before its expiry")
            return
        }
        f.time.advance(by: 0.25)
        #expect(await f.coordinator.pskLookup(idBytes: id) == .refused(.expired))
        // Judging doesn't end it: the timer does.
        #expect(await f.coordinator.open == invitation)
    }

    @Test func lookupAfterShutdownIsInvalid() async throws {
        let f = try await Fixture()
        let invitation = try await created(f.coordinator)
        await f.coordinator.shutdown()
        #expect(await f.coordinator.pskLookup(idBytes: try idBytes(invitation)) == .refused(.invalid))
    }

    @Test func noticesArriveInOrder() async throws {
        let f = try await Fixture()
        let a = try await created(f.coordinator)
        try await f.coordinator.cancel(id: a.id)
        let b = try await created(f.coordinator)
        let c = try await created(f.coordinator)
        let device = try await f.coordinator.redeem(
            proof(for: c, hash: hash(1)), handshakeHash: hash(1), deviceName: "A", key: key(1)
        )
        #expect(await f.events == [result(a.id, .cancelled), result(b.id, .cancelled), result(c.id, .paired, device)])
    }
}
