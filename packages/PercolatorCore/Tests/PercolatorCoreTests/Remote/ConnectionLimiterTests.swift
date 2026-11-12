import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ConnectionLimiterTests {
    @Test func eleventhHandshakeInAMinuteFromOneAddressIsRefused() async {
        let clock = ManualClock()
        let limiter = ConnectionLimiter(clock: clock)
        for _ in 0..<10 {
            let ticket = await limiter.admit(source: "10.0.0.1")
            #expect(ticket != nil)
            if let ticket { await limiter.release(ticket) }
        }
        #expect(await limiter.admit(source: "10.0.0.1") == nil)
        #expect(await limiter.admit(source: "10.0.0.2") != nil)
    }

    @Test func theWindowSlides() async {
        let clock = ManualClock()
        let limiter = ConnectionLimiter(handshakesPerMinute: 2, clock: clock)
        #expect(await limiter.admit(source: "a") != nil)
        clock.advance(by: .seconds(30))
        #expect(await limiter.admit(source: "a") != nil)
        #expect(await limiter.admit(source: "a") == nil)
        clock.advance(by: .seconds(31))   // the first one is 61 s old, the second 31 s
        #expect(await limiter.admit(source: "a") != nil)
        #expect(await limiter.admit(source: "a") == nil)
        clock.advance(by: .seconds(60))
        #expect(await limiter.admit(source: "a") != nil)
    }

    @Test func refusedAttemptsDoNotExtendTheLockout() async {
        let clock = ManualClock()
        let limiter = ConnectionLimiter(handshakesPerMinute: 1, clock: clock)
        #expect(await limiter.admit(source: "a") != nil)
        for _ in 0..<5 {
            clock.advance(by: .seconds(10))
            #expect(await limiter.admit(source: "a") == nil)
        }
        clock.advance(by: .seconds(10))
        #expect(await limiter.admit(source: "a") != nil)
    }

    @Test func preAuthCapRefusesAndReleaseFreesASlot() async throws {
        let limiter = ConnectionLimiter(maxPreAuth: 2, handshakesPerMinute: 100, clock: ManualClock())
        let first = try #require(await limiter.admit(source: "a"))
        _ = try #require(await limiter.admit(source: "b"))
        #expect(await limiter.admit(source: "c") == nil)
        await limiter.release(first)
        #expect(await limiter.admit(source: "c") != nil)
    }

    @Test func adoptedCapRefusesAndMovingOutOfPreAuthFreesThatSlot() async throws {
        let limiter = ConnectionLimiter(maxPreAuth: 2, maxAdopted: 1, handshakesPerMinute: 100, clock: ManualClock())
        let first = try #require(await limiter.admit(source: "a"))
        let second = try #require(await limiter.admit(source: "b"))
        #expect(await limiter.authenticated(first))
        #expect(await limiter.preAuthCount == 1)
        #expect(await limiter.authenticated(second) == false)
        #expect(await limiter.admit(source: "c") != nil)   // first left pre-auth
        await limiter.release(first)
        #expect(await limiter.authenticated(second))
    }

    @Test func doubleReleaseAndUnknownTicketAreHarmless() async throws {
        let limiter = ConnectionLimiter(maxPreAuth: 1, maxAdopted: 1, handshakesPerMinute: 100, clock: ManualClock())
        let ticket = try #require(await limiter.admit(source: "a"))
        #expect(await limiter.authenticated(ticket))
        #expect(await limiter.authenticated(ticket) == false)
        await limiter.release(ticket)
        await limiter.release(ticket)
        #expect(await limiter.adoptedCount == 0)
        #expect(await limiter.preAuthCount == 0)
        let other = try #require(await limiter.admit(source: "a"))
        #expect(await limiter.authenticated(other))
    }

    // MARK: Per-source pre-auth cap (#531)

    @Test func oneSourceCannotHoldMoreThanItsPreAuthCap() async throws {
        let limiter = ConnectionLimiter(maxPreAuthPerSource: 2, handshakesPerMinute: 100, clock: ManualClock())
        let first = try #require(await limiter.admit(source: "10.0.0.1"))
        _ = try #require(await limiter.admit(source: "10.0.0.1"))
        #expect(await limiter.admit(source: "10.0.0.1") == nil)
        #expect(await limiter.admit(source: "10.0.0.2") != nil)
        await limiter.release(first)
        #expect(await limiter.admit(source: "10.0.0.1") != nil)
    }

    @Test func preAuthCapIsSharedWithinASlash64() async {
        let limiter = ConnectionLimiter(maxPreAuthPerSource: 2, handshakesPerMinute: 100, clock: ManualClock())
        #expect(await limiter.admit(source: "2001:db8:0:1::1") != nil)
        #expect(await limiter.admit(source: "2001:db8:0:1::2") != nil)
        #expect(await limiter.admit(source: "2001:db8:0:1::3") == nil)
        #expect(await limiter.admit(source: "2001:db8:0:2::1") != nil)
    }

    @Test func authenticatingFreesTheSourcesPreAuthSlot() async throws {
        let limiter = ConnectionLimiter(maxPreAuthPerSource: 1, handshakesPerMinute: 100, clock: ManualClock())
        let ticket = try #require(await limiter.admit(source: "a"))
        #expect(await limiter.admit(source: "a") == nil)
        #expect(await limiter.authenticated(ticket))
        #expect(await limiter.admit(source: "a") != nil)
    }

    @Test func doubleReleaseDoesNotRefundAnotherTicketsSlot() async throws {
        let limiter = ConnectionLimiter(maxPreAuthPerSource: 2, handshakesPerMinute: 100, clock: ManualClock())
        let first = try #require(await limiter.admit(source: "a"))
        _ = try #require(await limiter.admit(source: "a"))
        await limiter.release(first)
        await limiter.release(first)
        #expect(await limiter.authenticated(first) == false)
        _ = try #require(await limiter.admit(source: "a"))
        #expect(await limiter.admit(source: "a") == nil)
        #expect(await limiter.preAuthSourceCount == 1)
    }

    @Test func aPairedDeviceConnectsWhileTwoSourcesFillTheirCaps() async throws {
        // The #531 attack: two sources hold every slot they can; a third (the paired device) still gets in.
        let limiter = ConnectionLimiter(handshakesPerMinute: 100, clock: ManualClock())
        for source in ["198.51.100.1", "203.0.113.1"] {
            for _ in 0..<ConnectionLimiter.defaultMaxPreAuthPerSource { #expect(await limiter.admit(source: source) != nil) }
            #expect(await limiter.admit(source: source) == nil)
        }
        let device = try #require(await limiter.admit(source: "192.0.2.7"))
        #expect(await limiter.authenticated(device))
    }

    @Test func preAuthSourcesLeaveWhenTheirLastTicketDoes() async throws {
        let limiter = ConnectionLimiter(handshakesPerMinute: 100, clock: ManualClock())
        let first = try #require(await limiter.admit(source: "a"))
        let second = try #require(await limiter.admit(source: "b"))
        #expect(await limiter.preAuthSourceCount == 2)
        await limiter.release(first)
        #expect(await limiter.authenticated(second))
        #expect(await limiter.preAuthSourceCount == 0)
    }

    @Test func staleSourcesArePruned() async {
        let clock = ManualClock()
        let limiter = ConnectionLimiter(maxPreAuth: 100, clock: clock)
        for index in 0..<50 { _ = await limiter.admit(source: "peer-\(index)") }
        #expect(await limiter.trackedSourceCount == 50)
        clock.advance(by: .seconds(61))
        _ = await limiter.admit(source: "fresh")
        #expect(await limiter.trackedSourceCount == 1)
    }

    // MARK: Per-/64 budget (#523)

    @Test func addressesInOneSlash64ShareABudget() async {
        let limiter = ConnectionLimiter(maxPreAuth: 100, handshakesPerMinute: 2, clock: ManualClock())
        #expect(await limiter.admit(source: "2001:db8:0:1::1") != nil)
        #expect(await limiter.admit(source: "2001:db8:0:1::2") != nil)
        #expect(await limiter.admit(source: "2001:db8:0:1:ffff::9") == nil)
        #expect(await limiter.admit(source: "2001:db8:0:2::1") != nil)
        #expect(await limiter.trackedSourceCount == 2)
    }

    @Test func ticketKeepsTheRawAddress() async throws {
        let limiter = ConnectionLimiter(clock: ManualClock())
        let ticket = try #require(await limiter.admit(source: "2001:db8::7"))
        #expect(ticket.source == "2001:db8::7")
    }

    @Test func trackedSourcesAreBoundedAndANewOneIsRefusedWhileFull() async {
        let clock = ManualClock()
        let limiter = ConnectionLimiter(maxPreAuth: 1000, maxTrackedSources: 3, clock: clock)
        for index in 0..<3 { #expect(await limiter.admit(source: "10.0.0.\(index)") != nil) }
        #expect(await limiter.admit(source: "10.0.0.9") == nil)
        #expect(await limiter.trackedSourceCount == 3)
        // A tracked source still has its budget.
        #expect(await limiter.admit(source: "10.0.0.1") != nil)
        clock.advance(by: .seconds(60))
        #expect(await limiter.admit(source: "10.0.0.9") != nil)
        #expect(await limiter.trackedSourceCount == 1)
    }

    @Test func manyAdmissionsOverTimeKeepTheLogBounded() async {
        let clock = ManualClock()
        let limiter = ConnectionLimiter(maxPreAuth: 100_000, handshakesPerMinute: 100, clock: clock)
        for round in 0..<20 {
            for index in 0..<100 { _ = await limiter.admit(source: "10.\(round).0.\(index)") }
            clock.advance(by: .seconds(61))
        }
        _ = await limiter.admit(source: "fresh")
        #expect(await limiter.trackedSourceCount == 1)
        // Storage held for the log (expired entries are compacted away, not kept behind a cursor).
        #expect(await limiter.loggedAdmissionStorage <= 2)
    }

    // MARK: Global unknown-key cap (#523)

    @Test func unknownKeysPastTheGlobalCapAreRefusedThroughTheCooldown() async {
        let clock = ManualClock()
        let limiter = ConnectionLimiter(unknownKeysPerMinute: 3, unknownKeyCooldown: .seconds(300), clock: clock)
        for _ in 0..<3 { #expect(await limiter.admitUnknownKey()) }
        #expect(await limiter.admitUnknownKey() == false)
        // The window alone would allow it again; the cooldown doesn't.
        clock.advance(by: .seconds(61))
        #expect(await limiter.admitUnknownKey() == false)
        clock.advance(by: .seconds(238))
        #expect(await limiter.admitUnknownKey() == false)
        clock.advance(by: .seconds(1))
        #expect(await limiter.admitUnknownKey())
    }

    @Test func unknownKeysUnderTheCapSlideWithTheWindow() async {
        let clock = ManualClock()
        let limiter = ConnectionLimiter(unknownKeysPerMinute: 2, clock: clock)
        #expect(await limiter.admitUnknownKey())
        clock.advance(by: .seconds(30))
        #expect(await limiter.admitUnknownKey())
        clock.advance(by: .seconds(31))   // the first left the window: no trip
        #expect(await limiter.admitUnknownKey())
    }

    @Test func refusalsDuringTheCooldownDoNotExtendIt() async {
        let clock = ManualClock()
        let limiter = ConnectionLimiter(unknownKeysPerMinute: 1, unknownKeyCooldown: .seconds(100), clock: clock)
        #expect(await limiter.admitUnknownKey())
        #expect(await limiter.admitUnknownKey() == false)   // trips at t=0
        for _ in 0..<9 {
            clock.advance(by: .seconds(10))
            #expect(await limiter.admitUnknownKey() == false)
        }
        clock.advance(by: .seconds(10))
        #expect(await limiter.admitUnknownKey())
    }
}
