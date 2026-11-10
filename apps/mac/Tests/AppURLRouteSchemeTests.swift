import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct AppURLRouteSchemeTests {
    @Test func theSchemeIsThisConfigurations() {
        #if DEBUG
        #expect(AppURLRoute.scheme == "percolator-dev")
        #else
        #expect(AppURLRoute.scheme == "percolator")
        #endif
    }

    @Test func aSessionURLRoundTripsWithThisConfigurationsScheme() {
        let here = HostID(rawValue: "mac")
        let id = SessionID(host: here)
        #expect(AppURLRoute.sessionURL(id).scheme == AppURLRoute.scheme)
        #expect(AppURLRoute.parse(AppURLRoute.sessionURL(id), localHost: here) == .session(id))
    }
}
