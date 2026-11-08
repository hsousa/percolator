import Foundation
import Testing
@testable import PercolatorClient

/// #278: a forward bound to the same local port as its remote port rewrites nothing.
@Suite(.timeLimit(.minutes(1))) struct RemoteLoopbackRewriteSamePortTests {
    private func forwarded(_ rewrite: RemoteLoopbackRewrite, _ text: String) -> String? {
        rewrite.forwarded(URL(string: text)!)?.absoluteString
    }

    private func original(_ rewrite: RemoteLoopbackRewrite, _ text: String) -> String? {
        rewrite.original(URL(string: text)!)?.absoluteString
    }

    private func classify(_ rewrite: RemoteLoopbackRewrite, _ text: String) -> RemoteLoopbackRewrite.Navigation {
        rewrite.classify(URL(string: text)!)
    }

    @Test func aSamePortForwardIsTheIdentityBothWays() {
        let rewrite = RemoteLoopbackRewrite(forwards: [3000: 3000])
        let text = "http://localhost:3000/a/b?x=1&y=2#frag"
        #expect(forwarded(rewrite, text) == text)
        #expect(original(rewrite, text) == text)
        #expect(rewrite.original(text) == text)
        #expect(classify(rewrite, text) == .alreadyForwarded)
    }

    @Test func withoutALeaseAUrlStillNeedsAForwardAndOtherPortsToo() {
        #expect(classify(RemoteLoopbackRewrite(), "http://localhost:3000/") == .forward(remotePort: 3000))
        let rewrite = RemoteLoopbackRewrite(forwards: [3000: 3000])
        #expect(classify(rewrite, "http://localhost:4000/") == .forward(remotePort: 4000))
        #expect(forwarded(rewrite, "http://localhost:4000/") == nil)
        #expect(original(rewrite, "http://localhost:4000/") == nil)
    }

    /// Edge: a random fallback local port equal to another remote's same-port local port must not remap that port.
    @Test func aFallbackPortEqualToASamePortRemoteNeverMapsItAway() {
        let rewrite = RemoteLoopbackRewrite(forwards: [4000: 3000, 3000: 3000])
        #expect(original(rewrite, "http://localhost:3000/x?q=1") == "http://localhost:3000/x?q=1")
        #expect(classify(rewrite, "http://localhost:3000/x") == .alreadyForwarded)
        #expect(forwarded(rewrite, "http://localhost:3000/x") == "http://localhost:3000/x")
    }

    /// Edge: the default port of the scheme as the same-port local port.
    @Test func defaultPortsRoundTripWithoutGainingAPort() {
        let http = RemoteLoopbackRewrite(forwards: [80: 80])
        #expect(forwarded(http, "http://localhost/p") == "http://localhost/p")
        #expect(original(http, "http://localhost:80/p") == "http://localhost/p")
        #expect(classify(http, "http://localhost/p") == .alreadyForwarded)
        let https = RemoteLoopbackRewrite(forwards: [443: 443])
        #expect(forwarded(https, "https://localhost/p") == "https://localhost/p")
        #expect(original(https, "https://localhost:443/p") == "https://localhost/p")
        #expect(classify(https, "https://localhost/p") == .alreadyForwarded)
    }

    /// A non-same-port lease whose local port is the scheme's default: the default is elided on `forwarded`, implied on `original`.
    @Test func aLeaseOnADefaultLocalPortElidesItAndMapsBack() {
        let http = RemoteLoopbackRewrite(forwards: [3000: 80])
        #expect(forwarded(http, "http://localhost:3000/") == "http://localhost/")
        #expect(original(http, "http://localhost/") == "http://localhost:3000/")
        #expect(classify(http, "http://localhost/") == .alreadyForwarded)
        let https = RemoteLoopbackRewrite(forwards: [3000: 443])
        #expect(forwarded(https, "https://localhost:3000/") == "https://localhost/")
        #expect(original(https, "https://localhost/") == "https://localhost:3000/")
        #expect(classify(https, "https://localhost/") == .alreadyForwarded)
    }

    /// Edge: 443 is only elided for https; an http URL on :443 keeps its port.
    @Test func aDefaultPortOfAnotherSchemeIsNotElided() {
        let rewrite = RemoteLoopbackRewrite(forwards: [443: 443])
        #expect(forwarded(rewrite, "http://localhost:443/") == "http://localhost:443/")
        #expect(original(rewrite, "http://localhost:443/") == "http://localhost:443/")
        #expect(classify(rewrite, "https://localhost/") == .alreadyForwarded)
        #expect(classify(rewrite, "http://localhost/") == .forward(remotePort: 80))
    }

    /// Edge: a trailing-dot host keeps its validated spelling; a non-default https port stays.
    @Test func trailingDotHostsAndExplicitHttpsPortsAreIdentity() {
        let rewrite = RemoteLoopbackRewrite(forwards: [3000: 3000, 8443: 8443])
        #expect(forwarded(rewrite, "http://localhost.:3000/x") == "http://localhost.:3000/x")
        #expect(original(rewrite, "http://localhost.:3000/x") == "http://localhost.:3000/x")
        #expect(forwarded(rewrite, "http://LocalHost.:3000/x") == "http://localhost.:3000/x")
        #expect(classify(rewrite, "http://localhost.:3000/x") == .alreadyForwarded)
        #expect(forwarded(rewrite, "https://localhost:8443/x") == "https://localhost:8443/x")
        #expect(original(rewrite, "https://localhost:8443/x") == "https://localhost:8443/x")
        #expect(classify(rewrite, "https://localhost:8443/x") == .alreadyForwarded)
    }

    @Test func userinfoQueryAndFragmentSurvive() {
        let rewrite = RemoteLoopbackRewrite(forwards: [3000: 3000])
        let text = "http://user:p%40ss@localhost:3000/a%20b?x=%2F&y#f%20g"
        #expect(forwarded(rewrite, text) == text)
        #expect(original(rewrite, text) == text)
    }

    /// Edge: numeric spellings still normalise to `127.0.0.1`; names keep their validated spelling.
    @Test func numericLoopbacksNormaliseAndNamesKeepTheirs() {
        let rewrite = RemoteLoopbackRewrite(forwards: [3000: 3000])
        #expect(forwarded(rewrite, "http://[::1]:3000/x") == "http://127.0.0.1:3000/x")
        #expect(forwarded(rewrite, "http://127.5.6.7:3000/x") == "http://127.0.0.1:3000/x")
        #expect(original(rewrite, "http://[::1]:3000/x") == "http://127.0.0.1:3000/x")
        #expect(forwarded(rewrite, "http://App.Localhost:3000/x") == "http://app.localhost:3000/x")
        #expect(classify(rewrite, "http://[::1]:3000/x") == .alreadyForwarded)
    }

    /// Edge: a non-loopback URL is never rewritten, whatever the port.
    @Test func nonLoopbackUrlsAreNeverTouched() {
        let rewrite = RemoteLoopbackRewrite(forwards: [3000: 3000])
        let urls = ["http://example.com:3000/", "http://localhost.evil.com:3000/", "http://0.0.0.0:3000/"]
        for text in urls {
            #expect(forwarded(rewrite, text) == nil)
            #expect(original(rewrite, text) == nil)
            #expect(rewrite.original(text) == text)
            #expect(classify(rewrite, text) == .direct)
        }
    }
}
