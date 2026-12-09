import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

private let deviceA = "AAAAAAAA-0000-4000-8000-00000000000A"
private let deviceB = "BBBBBBBB-0000-4000-8000-00000000000B"
private let deviceC = "CCCCCCCC-0000-4000-8000-00000000000C"

/// What a keeper test changes.
private final class World: Sendable {
    let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    let owned = Mutex<[SessionID: Set<String>]>([:])
    let booted = Mutex<Set<String>>([])
    let listFails = Mutex(false)
    let changes = Mutex(0)

    func advance(minutes: Double) { date.withLock { $0 = $0.addingTimeInterval(minutes * 60) } }
    var now: Date { date.withLock { $0 } }
}

/// Pins (#1306, ADR 0044): extend, never shorten; expire; who they cover.
@Suite(.timeLimit(.minutes(1))) struct SimulatorPinsTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private let other = SessionID(host: HostID(rawValue: "h"), local: "o")

    private func make() -> (World, SimulatorPins, SimulatorKeeper) {
        let world = World()
        let pins = SimulatorPins(now: { world.now })
        let keeper = SimulatorKeeper(
            pins: pins, ownedUDIDs: { id in world.owned.withLock { $0[id] } },
            bootedUDIDs: {
                if world.listFails.withLock({ $0 }) { throw SimctlError.timedOut }
                return world.booted.withLock { $0 }
            },
            changed: { world.changes.withLock { $0 += 1 } })
        return (world, pins, keeper)
    }

    @Test func aPinExtendsAndNeverShortens() async {
        let (world, pins, _) = make()
        let start = world.now
        #expect(await pins.pin([deviceA], minutes: 30, by: session) == [deviceA: start.addingTimeInterval(1800)])
        #expect(await pins.pin([deviceA], minutes: 10, by: other) == [deviceA: start.addingTimeInterval(1800)], "never shorter")
        #expect(await pins.active(deviceA)?.bySessionID == session, "a pin that doesn't extend leaves its pinner")
        #expect(await pins.active(deviceA)?.keptAt == start, "nor when it was placed")
        world.advance(minutes: 10)
        #expect(await pins.pin([deviceA.lowercased()], minutes: 60, by: nil) == [deviceA: world.now.addingTimeInterval(3600)])
        #expect(await pins.active(deviceA) == SimulatorPins.Pin(keptUntil: world.now.addingTimeInterval(3600), bySessionID: nil, keptAt: world.now))
    }

    @Test func anExpiredPinIsDropped() async {
        let (world, pins, _) = make()
        await pins.pin([deviceA], minutes: 1, by: session)
        await pins.pin([deviceB], minutes: 5, by: session)
        world.advance(minutes: 1)
        #expect(await pins.active(deviceA) == nil, "ends at keptUntil")
        #expect(Set(await pins.active().keys) == [deviceB])
        world.advance(minutes: 5)
        #expect(await pins.active().isEmpty)
    }

    /// An archive (#1330): the person's shorter pin and another session's stay.
    @Test func releasingASessionLeavesEveryoneElsesPins() async {
        let (world, pins, _) = make()
        await pins.pin([deviceA], minutes: 10, by: nil)
        await pins.pin([deviceA, deviceB], minutes: 60, by: session)
        await pins.pin([deviceC], minutes: 5, by: other)
        await pins.noteToolUse(session: session, udid: deviceB)
        await pins.release(session: session)
        #expect(await pins.active(deviceA) == SimulatorPins.Pin(keptUntil: world.now.addingTimeInterval(600), bySessionID: nil, keptAt: world.now))
        #expect(Set(await pins.active().keys) == [deviceA, deviceC])
        #expect(await pins.recentToolUDIDs(session: session).isEmpty)
    }

    /// A late pin of the session being abandoned (about to be taken back) doesn't keep its device.
    @Test func onlyOthersPinsHoldAnAbandonedDevice() async {
        let (world, pins, _) = make()
        await pins.pin([deviceA], minutes: 10, by: session)
        #expect(await !pins.isPinned(deviceA.lowercased(), ignoring: [session]))
        #expect(await pins.isPinned(deviceA, ignoring: [other]))
        await pins.pin([deviceA], minutes: 5, by: nil)
        #expect(await pins.isPinned(deviceA, ignoring: [session]), "the person's, shorter")
        world.advance(minutes: 5)
        #expect(await !pins.isPinned(deviceA, ignoring: [session]), "expired")
    }

    /// The session was archived while its devices were being listed: the pin doesn't outlive the release.
    @Test func aPinPlacedForASessionNoLongerLiveIsTakenBack() async {
        var (world, pins, keeper) = make()
        keeper.isLive = { _ in false }
        world.owned.withLock { $0[session] = [deviceA] }
        world.booted.withLock { $0 = [deviceA] }
        await keeper.pinAutomatically(session: session)
        #expect(await pins.active().isEmpty)
        await expectCode(.notFound) {
            _ = try await keeper.keep(SimulatorKeepParams(sessionID: session, udid: deviceA), validator: SimulatorProvider.validateUUID)
        }
        #expect(await pins.active().isEmpty)
    }

    @Test(arguments: [(0, 1), (500, 120), (45, 45)])
    func minutesAreClamped(_ minutes: Int, _ expected: Int) async {
        let (world, pins, _) = make()
        let kept = await pins.pin([deviceA], minutes: minutes, by: session)
        #expect(kept[deviceA] == world.now.addingTimeInterval(TimeInterval(expected * 60)))
    }

    @Test func toolUseCountsForThirtyMinutes() async {
        let (world, pins, _) = make()
        await pins.noteToolUse(session: session, udid: deviceA.lowercased())
        world.advance(minutes: 20)
        await pins.noteToolUse(session: session, udid: deviceB)
        #expect(await pins.recentToolUDIDs(session: session) == [deviceA, deviceB])
        #expect(await pins.recentToolUDIDs(session: other).isEmpty)
        world.advance(minutes: 10.5)
        #expect(await pins.recentToolUDIDs(session: session) == [deviceB])
    }

    // MARK: Automatic pin

    @Test func theAutomaticPinCoversBootedOwnedAndRecentlyUsedDevices() async {
        let (world, pins, keeper) = make()
        world.owned.withLock { $0[session] = [deviceA.lowercased(), deviceC] }
        world.booted.withLock { $0 = [deviceA, deviceB] }
        await pins.noteToolUse(session: session, udid: deviceB)
        await keeper.pinAutomatically(session: session)
        let active = await pins.active()
        #expect(Set(active.keys) == [deviceA, deviceB], "C isn't booted")
        #expect(active[deviceA] == SimulatorPins.Pin(keptUntil: world.now.addingTimeInterval(1800), bySessionID: session, keptAt: world.now))
        #expect(world.changes.withLock { $0 } == 1)
    }

    @Test func nothingBootedOrAnUnreadableListPinsNothing() async {
        let (world, pins, keeper) = make()
        world.owned.withLock { $0[session] = [deviceA] }
        await keeper.pinAutomatically(session: session)
        #expect(await pins.active().isEmpty)
        world.booted.withLock { $0 = [deviceA] }
        world.listFails.withLock { $0 = true }
        await keeper.pinAutomatically(session: session)
        #expect(await pins.active().isEmpty)
        await keeper.pinAutomatically(session: other)
        #expect(await pins.active().isEmpty, "a session with no device")
        #expect(world.changes.withLock { $0 } == 0)
    }

    @Test func anUnknownOrArchivedSessionPinsNothingNotEvenWhatItsToolsUsed() async {
        let (world, pins, keeper) = make()
        world.booted.withLock { $0 = [deviceA] }
        await pins.noteToolUse(session: other, udid: deviceA)
        await keeper.pinAutomatically(session: other)
        #expect(await pins.active().isEmpty)
    }

    @Test func aShutDownDevicesPinIsDropped() async {
        let (_, pins, _) = make()
        await pins.pin([deviceA, deviceB], minutes: 120, by: nil)
        await pins.retain(booted: [deviceB])
        #expect(Set(await pins.active().keys) == [deviceB])
    }

    @Test func oldToolUsesOfEverySessionArePrunedOnTheNextUse() async {
        let (world, pins, _) = make()
        await pins.noteToolUse(session: other, udid: deviceA)
        world.advance(minutes: 31)
        await pins.noteToolUse(session: session, udid: deviceB)
        #expect(await pins.toolUseSessions == [session])
    }

    @Test func aToolUseOlderThanThirtyMinutesIsNotPinned() async {
        let (world, pins, keeper) = make()
        world.owned.withLock { $0[session] = [] }
        world.booted.withLock { $0 = [deviceA] }
        await pins.noteToolUse(session: session, udid: deviceA)
        world.advance(minutes: 31)
        await keeper.pinAutomatically(session: session)
        #expect(await pins.active().isEmpty)
    }

    // MARK: simulator.keep

    @Test func keepWithoutAUDIDTakesTheSessionsBootedOwnedOnes() async throws {
        let (world, _, keeper) = make()
        world.owned.withLock { $0[session] = [deviceA, deviceC] }
        world.booted.withLock { $0 = [deviceA, deviceB] }
        let kept = try await keeper.keep(SimulatorKeepParams(sessionID: session, minutes: 45), validator: SimulatorProvider.validateUUID)
        #expect(kept == SimulatorKept(devices: [SimulatorKept.Device(udid: deviceA, keptUntil: world.now.addingTimeInterval(45 * 60))]))
    }

    /// Isolation off: the agent drives a shared device its checkout doesn't own; keep without a udid still covers it.
    @Test func keepWithoutAUDIDAlsoTakesWhatItsToolsUsed() async throws {
        let (world, pins, keeper) = make()
        world.owned.withLock { $0[session] = [] }
        world.booted.withLock { $0 = [deviceB] }
        await pins.noteToolUse(session: session, udid: deviceB)
        let kept = try await keeper.keep(SimulatorKeepParams(sessionID: session), validator: SimulatorProvider.validateUUID)
        #expect(kept.devices.map(\.udid) == [deviceB])
    }

    @Test func keepWithNothingBootedIsNotFound() async {
        let (world, _, keeper) = make()
        world.owned.withLock { $0[session] = [deviceA] }
        await expectCode(.notFound) {
            _ = try await keeper.keep(SimulatorKeepParams(sessionID: session), validator: SimulatorProvider.validateUUID)
        }
        await expectCode(.notFound) {
            _ = try await keeper.keep(SimulatorKeepParams(sessionID: session, udid: deviceB), validator: SimulatorProvider.validateUUID)
        }
        await expectCode(.invalidRequest) {
            _ = try await keeper.keep(SimulatorKeepParams(sessionID: session, udid: "nope"), validator: SimulatorProvider.validateUUID)
        }
        world.listFails.withLock { $0 = true }
        await expectCode(.simulatorUnavailable) {
            _ = try await keeper.keep(SimulatorKeepParams(sessionID: session), validator: SimulatorProvider.validateUUID)
        }
        #expect(world.changes.withLock { $0 } == 0)
    }

    @Test func keepANamedDeviceDefaultsToThirtyMinutesAndClamps() async throws {
        let (world, _, keeper) = make()
        world.booted.withLock { $0 = [deviceB] }
        let named = try await keeper.keep(SimulatorKeepParams(sessionID: session, udid: deviceB.lowercased()), validator: SimulatorProvider.validateUUID)
        #expect(named.devices == [SimulatorKept.Device(udid: deviceB, keptUntil: world.now.addingTimeInterval(1800))])
        let long = try await keeper.keep(SimulatorKeepParams(sessionID: session, udid: deviceB, minutes: 999), validator: SimulatorProvider.validateUUID)
        #expect(long.devices.first?.keptUntil == world.now.addingTimeInterval(120 * 60))
    }

    @Test func thePersonsKeepIsTheirsAndSkipsADeviceThatIsNotBooted() async throws {
        let (world, pins, keeper) = make()
        try await keeper.personKeep(SlotSimulatorKeepParams(udid: deviceA), validator: SimulatorProvider.validateUUID)
        #expect(await pins.active().isEmpty)
        world.booted.withLock { $0 = [deviceA] }
        try await keeper.personKeep(SlotSimulatorKeepParams(udid: deviceA), validator: SimulatorProvider.validateUUID)
        #expect(await pins.active(deviceA) == SimulatorPins.Pin(keptUntil: world.now.addingTimeInterval(1800), bySessionID: nil, keptAt: world.now))
        await expectCode(.invalidRequest) {
            try await keeper.personKeep(SlotSimulatorKeepParams(udid: "../x"), validator: SimulatorProvider.validateUUID)
        }
        world.listFails.withLock { $0 = true }
        await expectCode(.simulatorUnavailable) {
            try await keeper.personKeep(SlotSimulatorKeepParams(udid: deviceA), validator: SimulatorProvider.validateUUID)
        }
    }
}
