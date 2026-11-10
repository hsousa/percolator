import PercolatorProtocol

/// A session on one host. Session ids are qualified by the daemon's `HostID`, which isn't unique across Macs, so
/// anything that names a session across hosts (a window's viewing report, a notification click) carries the host too.
public struct HostSession: Hashable, Sendable {
    public let host: HostRef
    public let session: SessionID

    public init(host: HostRef, session: SessionID) {
        self.host = host
        self.session = session
    }
}
