import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #524 (ADR 0007): a source (rate key: IPv6 by /64) whose pairing was denied, expired or dropped is refused with
/// `pairingPaused` for the cooldown; past `quietAfter` prompts in the hour, prompts are `quiet` (no notification).
@Suite(.timeLimit(.minutes(1))) struct PairingThrottleTests {
    private struct Fixture {
        let temp: TempDir
        let clock = ManualClock()
        let store: DeviceStore
        let coordinator: PairingCoordinator

        init(maxCoolingSources: Int = 4096) async throws {
            temp = try TempDir()
            store = DeviceStore(file: temp.url.appending(path: "remote/devices.json"))
            await store.load()
            coordinator = PairingCoordinator(notify: { _ in }, deviceStore: store, clock: clock, maxCoolingSources: maxCoolingSources)
        }

        func request(_ source: String, key byte: UInt8 = 1) async throws -> PairingInfo {
            try await coordinator.request(
                deviceName: "d", key: Data(repeating: byte, count: 32), handshakeHash: Data(repeating: 3, count: 32), source: source
            ).info
        }
    }

    private static let a = "2001:db8:1:2::5"
    private static let aSameSlash64 = "2001:db8:1:2:ffff::9"
    private static let b = "2001:db8:9:9::5"

    private func code(_ body: () async throws -> some Any) async -> ProtocolError.Code? {
        do {
            _ = try await body()
            return nil
        } catch {
            return (error as? ProtocolError)?.code
        }
    }

    @Test func aDeniedSourceIsPausedForTheCooldownAndOtherSourcesAreNot() async throws {
        let f = try await Fixture()
        try await f.coordinator.deny(id: f.request(Self.a).id)

        #expect(await code { try await f.request(Self.a) } == .pairingPaused)
        // The same /64 under another address is the same source.
        #expect(await code { try await f.request(Self.aSameSlash64) } == .pairingPaused)
        // Another source asks normally.
        try await f.coordinator.deny(id: f.request(Self.b).id)

        f.clock.advance(by: PairingCoordinator.cooldown - .seconds(1))
        #expect(await code { try await f.request(Self.a) } == .pairingPaused)
        f.clock.advance(by: .seconds(1))
        #expect(await code { try await f.request(Self.a) } == nil)
    }

    @Test func anExpiredRequestPausesItsSourceFromWhenItExpired() async throws {
        let f = try await Fixture()
        _ = try await f.request(Self.a)
        await f.clock.waitForSleepers()
        f.clock.advance(by: .seconds(120))
        #expect(await waitFor { await f.coordinator.pending == nil })

        #expect(await code { try await f.request(Self.a) } == .pairingPaused)
        f.clock.advance(by: PairingCoordinator.cooldown)
        #expect(await code { try await f.request(Self.a) } == nil)
    }

    /// A device that leaves before the person answers can't raise the prompt again straight away.
    @Test func aDroppedRequestPausesItsSource() async throws {
        let f = try await Fixture()
        await f.coordinator.connectionGone(id: try f.request(Self.a).id)
        #expect(await code { try await f.request(Self.a) } == .pairingPaused)
    }

    @Test func approvalLeavesNoCooldown() async throws {
        let f = try await Fixture()
        try await f.coordinator.approve(id: f.request(Self.a).id)
        #expect(await code { try await f.request(Self.a, key: 2) } == nil)
    }

    /// A request without a source (tests, local callers) is never paused and pauses nothing.
    @Test func noSourceIsNeverPaused() async throws {
        let f = try await Fixture()
        let first = try await f.coordinator.request(deviceName: nil, key: Data(repeating: 1, count: 32), handshakeHash: Data(count: 32))
        try await f.coordinator.deny(id: first.info.id)
        let again = try await f.coordinator.request(deviceName: nil, key: Data(repeating: 1, count: 32), handshakeHash: Data(count: 32))
        #expect(again.info.quiet == nil)
    }

    /// Bounded memory: past the cap the soonest-ending cooldown is dropped for the new one.
    @Test func coolingSourcesAreCappedDroppingTheSoonestToEnd() async throws {
        let f = try await Fixture(maxCoolingSources: 2)
        try await f.coordinator.deny(id: f.request("10.0.0.1").id)
        f.clock.advance(by: .seconds(1))
        try await f.coordinator.deny(id: f.request("10.0.0.2").id)
        f.clock.advance(by: .seconds(1))
        try await f.coordinator.deny(id: f.request("10.0.0.3").id)

        #expect(await f.coordinator.coolingSourceCount == 2)
        #expect(await code { try await f.request("10.0.0.2") } == .pairingPaused)
        #expect(await code { try await f.request("10.0.0.3") } == .pairingPaused)
        try await f.coordinator.deny(id: f.request("10.0.0.1").id)
    }

    @Test func expiredCooldownsArePruned() async throws {
        let f = try await Fixture()
        try await f.coordinator.deny(id: f.request(Self.a).id)
        f.clock.advance(by: PairingCoordinator.cooldown)
        try await f.coordinator.deny(id: f.request(Self.b).id)
        #expect(await f.coordinator.coolingSourceCount == 1)
    }

    @Test func promptsPastTheHourlyAllowanceAreQuietUntilTheHourRollsOn() async throws {
        let f = try await Fixture()
        var quiet: [Bool?] = []
        for index in 0...PairingCoordinator.notifiedPerHour {
            let info = try await f.request("10.0.1.\(index)")
            quiet.append(info.quiet)
            try await f.coordinator.deny(id: info.id)
            f.clock.advance(by: .seconds(60))
        }
        #expect(quiet == Array(repeating: nil, count: PairingCoordinator.notifiedPerHour) + [true])

        // Quiet prompts count too (a steady stream stays quiet): with only the first gone, the next is still quiet.
        f.clock.advance(by: .seconds(3600) - .seconds(60) * (PairingCoordinator.notifiedPerHour + 1))
        let stillQuiet = try await f.request("10.0.2.1")
        #expect(stillQuiet.quiet == true)
        try await f.coordinator.deny(id: stillQuiet.id)
        // Two more leave the window (the one just raised still counts): one more may notify.
        f.clock.advance(by: .seconds(120))
        let info = try await f.request("10.0.2.2")
        #expect(info.quiet == nil)
    }

    /// Paused refusals are not prompts: they never count towards the hour.
    @Test func pausedRefusalsDontCountAsPrompts() async throws {
        let f = try await Fixture()
        try await f.coordinator.deny(id: f.request(Self.a).id)
        for _ in 0..<10 { _ = await code { try await f.request(Self.a) } }
        for index in 1..<PairingCoordinator.notifiedPerHour {
            let info = try await f.request("10.0.3.\(index)")
            #expect(info.quiet == nil)
            try await f.coordinator.deny(id: info.id)
        }
    }
}
