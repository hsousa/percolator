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

    @Test func staleSourcesArePruned() async {
        let clock = ManualClock()
        let limiter = ConnectionLimiter(maxPreAuth: 100, clock: clock)
        for index in 0..<50 { _ = await limiter.admit(source: "peer-\(index)") }
        #expect(await limiter.trackedSourceCount == 50)
        clock.advance(by: .seconds(61))
        _ = await limiter.admit(source: "fresh")
        #expect(await limiter.trackedSourceCount == 1)
    }
}
