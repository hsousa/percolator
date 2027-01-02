import PercolatorProtocol

/// A remote a link or a panel asked for (#1411): the key its projects are found by, and the address to clone when none
/// holds it (#1726). Any of `RemoteKey`'s spellings.
public struct RemoteRequest: Hashable, Sendable {
    public let key: RemoteKey
    /// What Clone is filled in with: spelled as asked for (an ssh address stays one), without credentials.
    public let address: String

    public init?(parsing raw: String) {
        guard let key = RemoteKey(parsing: raw) else { return nil }
        self.key = key
        // An address `CloneSource` won't take (a password in it) still names a repository.
        address = (try? CloneSource(parsing: raw))?.url ?? "https://\(key.host)/\(key.path)"
    }
}
