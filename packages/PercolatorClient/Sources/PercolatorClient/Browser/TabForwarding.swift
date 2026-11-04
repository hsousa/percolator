import Foundation

/// One browser tab's leases on its host's forwards (#259), and the URL mapping they give. `target(for:)` takes a lease the
/// first time a loopback port is needed; `release()` gives them all back (tab closed, window closed, host switched), which
/// closes a listener nobody else holds. Main-actor: the page and its navigation delegate live there.
@MainActor
public final class TabForwarding {
    private let forwards: PortForwards
    /// Its session's auto-forwards (#278), held for the tab's life; nil on a host without them.
    private let autoForward: AutoForwardHold?
    private var leases: [UInt16: PortForwardLease] = [:]
    private var isReleased = false
    /// remote -> local port of the leases held now.
    public private(set) var rewrite = RemoteLoopbackRewrite()

    public init(forwards: PortForwards, autoForward: AutoForwardHold? = nil) {
        self.forwards = forwards
        self.autoForward = autoForward
    }

    /// The URL to load for `url`: its forward (leased now if needed) for a loopback URL, `url` itself otherwise or when
    /// it already is a forward URL. Throws `PortForwardError.closed` after `release()` or when the registry closed.
    public func target(for url: URL) async throws -> URL {
        guard case .forward(let remote) = rewrite.classify(url) else {
            return rewrite.forwarded(url) ?? url
        }
        if let dead = leases[remote], dead.isStopped {
            // Its local listener died: give it back and lease a live one (a new local port, so a new rewrite).
            leases[remote] = nil
            rewrite.forwards[remote] = nil
            await dead.release()
        }
        if leases[remote] == nil {
            guard !isReleased else { throw PortForwardError.closed }
            let lease = try await forwards.lease(remotePort: remote)
            if isReleased || leases[remote] != nil {
                // Released meanwhile, or a concurrent call took the lease first: this one is surplus.
                await lease.release()
                if isReleased { throw PortForwardError.closed }
            } else {
                leases[remote] = lease
                rewrite.forwards[remote] = lease.localPort
            }
        }
        return rewrite.forwarded(url) ?? url
    }

    public func original(_ url: URL) -> URL { rewrite.original(url) ?? url }
    public func original(_ text: String) -> String { rewrite.original(text) }
    public func classify(_ url: URL) -> RemoteLoopbackRewrite.Navigation { rewrite.classify(url) }

    /// The lease an original loopback URL goes through, if held.
    public func lease(for originalURL: URL) -> PortForwardLease? {
        RemoteLoopbackRewrite.remotePort(of: originalURL).flatMap { leases[$0] }
    }

    /// The host had nothing listening at this original URL's port when the last connection was accepted. Never for a
    /// stopped lease: a dead local listener is this Mac's fault, not the host's (the next `target` re-leases).
    public func isRefused(_ originalURL: URL) -> Bool {
        guard let lease = lease(for: originalURL), !lease.isStopped else { return false }
        return lease.isRefused
    }

    /// This original URL's forward has a dead local listener (a load through it fails on this Mac; `target` replaces it).
    public func isForwardStopped(_ originalURL: URL) -> Bool { lease(for: originalURL)?.isStopped ?? false }

    /// Gives every lease and the auto-forward hold back; later `target(for:)` throws. Safe to call twice.
    public func release() async {
        isReleased = true
        let held = Array(leases.values)
        leases = [:]
        rewrite = RemoteLoopbackRewrite()
        for lease in held { await lease.release() }
        await autoForward?.release()
    }
}
