import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `RouteRace` on its own: a second route that reaches its host after the winner (ignoring cancellation) is closed.
@Suite(.timeLimit(.minutes(1))) struct RouteRaceTests {
    private static func route(_ name: String) -> RemoteRoute {
        RemoteRoute(url: URL(string: "ws://\(name).example.com")!, hostOrigin: false)
    }

    @Test func aRouteReachedAfterTheWinnerIsClosed() async throws {
        let (winnerEnd, _) = LoopbackTransport.pair()
        let (lateEnd, _) = LoopbackTransport.pair()
        let opened = [OpenedTransport(), OpenedTransport()]
        opened[1].set(lateEnd)
        let routes = [Self.route("a"), Self.route("b")]
        let never = AsyncStream<Void> { _ in }
        let race = RouteRace(routes: routes, stagger: .zero, clock: ManualClock()) { route in
            let index = route == routes[0] ? 0 : 1
            let base = index == 0 ? winnerEnd : lateEnd
            // The late route waits until the race cancels it (the winner is in), then reaches its host anyway.
            if index == 1 {
                var iterator = never.makeAsyncIterator()
                _ = await iterator.next()
            }
            let secure = SecureTransport(base: base, role: .initiator, staticKey: Curve25519.KeyAgreement.PrivateKey())
            return RouteAttempt(route: route, invited: nil, opened: opened[index], outcome: .reached(secure, unpinned: nil))
        }
        var failures = RouteFailures()
        let winner = await race.run(failures: &failures)
        #expect(winner?.route == routes[0])
        #expect(lateEnd.cancelCount > 0, "the late route's connection is closed")
        #expect(winnerEnd.cancelCount == 0)
        #expect(failures.last == nil && failures.mismatch == nil)
    }

    @Test func noRoutesIsNoWinner() async {
        let race = RouteRace(routes: [], stagger: .milliseconds(10), clock: ManualClock()) { route in
            RouteAttempt(route: route, invited: nil, opened: OpenedTransport(), outcome: .down(URLError(.badURL)))
        }
        var failures = RouteFailures()
        let winner = await race.run(failures: &failures)
        #expect(winner == nil)
    }
}
