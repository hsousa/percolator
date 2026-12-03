import Foundation
import PercolatorProtocol

/// Clearing a site's stored data (#321): the person's `browserSites.clear` (the browser tab's Clear cookies and storage).
extension BrowserService {
    /// Clears cookies and storage of `site` (a canonical site: `PublicSuffix.site(forHost:)` or `PrivateHost.key` of itself, else `invalidRequest`
    /// with no host traffic). Person-only (`RequestHandler` refuses tools).
    ///
    /// One host op, `site.clear{site}` (no tab): the host clears the cookies of the site and its subdomains and the
    /// http/https storage of `<site>` and `www.<site>` (per origin, default ports; storage of other subdomains is NOT
    /// covered) through its own DevTools path on an internal hidden browser. That path bypasses the agent `cdp` gate, whose
    /// allowlist stays closed to `Storage.*`/`Network.*`, so this must never be reachable from a tool call. The host
    /// answers after its browser is gone; one clear runs at a time (a second answers `invalidRequest` "busy"), and it gives
    /// up after 10 s ("timed out"). A part that fails is reported after the other was tried (`invalidRequest`,
    /// "cookies"/"storage"). A host that doesn't know the op (`unknownOp`, an older host) is `invalidRequest` "The browser
    /// host is out of date; reopen the browser tabs to update it". User-facing wording must say "cookies and storage for
    /// this site", never "all site data": storage is `<site>` and `www.<site>` default-port http/https only, cookies cover
    /// every subdomain. A lost host, `stop` or a cancelled caller is `browserUnavailable` (as for any host op).
    func clearSiteData(project: String, site: String) async throws {
        _ = project // stored data is the browser profile's, shared by every project
        // A private host's site is the exact host (ADR 0024), narrower than its registrable site.
        guard PublicSuffix.site(forHost: site) == site || PrivateHost.key(forHost: site) == site else {
            throw ProtocolError(code: .invalidRequest, message: "\(site) isn't a site")
        }
        guard !stopped, let client else { throw Self.unavailable }
        do {
            // `localhost` stands for its address too: one op each.
            for name in site == "localhost" ? [site, "127.0.0.1"] : [site] {
                _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.siteClear, args: ["site": name]))
            }
        } catch {
            // `stop` cancels in-flight host requests: the caller sees the browser gone, not a cancellation.
            if stopped || error is CancellationError { throw Self.unavailable }
            // A host from before `site.clear` (kept running across a daemon update) doesn't know the op.
            if case .host(let code, _)? = error as? BrowserHostError, code == "unknownOp" {
                throw ProtocolError(code: .invalidRequest, message: "The browser host is out of date; reopen the browser tabs to update it")
            }
            throw Self.wireError(error)
        }
    }
}
