import PercolatorProtocol

/// A history's restores (Home tab, project page, #892): the ones in flight (their buttons disabled) and the refused
/// ones, one text per session (shown inline on that session's row). A session's text goes once a restore of it starts
/// again or succeeds, or once it leaves the history.
public struct HomeRestoreErrors: Equatable, Sendable {
    private var texts: [SessionID: String] = [:]
    private var inFlight: Set<SessionID> = []

    public init() {}

    public subscript(id: SessionID) -> String? { texts[id] }
    public var isEmpty: Bool { texts.isEmpty }

    /// Restores of `ids` start: the ones not already in flight are marked and returned (what to send); their earlier
    /// refusals no longer apply.
    @discardableResult
    public mutating func start(_ ids: some Sequence<SessionID>) -> Set<SessionID> {
        let pending = Set(ids).subtracting(inFlight)
        for id in pending { texts[id] = nil }
        inFlight.formUnion(pending)
        return pending
    }

    /// A restore of `id` ended: `failure` is the refusal's text, nil on success.
    public mutating func finish(_ id: SessionID, failure: String?) {
        inFlight.remove(id)
        texts[id] = failure
    }

    /// A restore of `id` is in flight.
    public func isRestoring(_ id: SessionID) -> Bool { inFlight.contains(id) }

    /// A restore of any of `ids` is in flight.
    public func isRestoring(any ids: Set<SessionID>) -> Bool { !inFlight.isDisjoint(with: ids) }

    /// Drops the texts of sessions no longer in the history (restored elsewhere, deleted).
    public mutating func keep(only ids: Set<SessionID>) {
        texts = texts.filter { ids.contains($0.key) }
    }
}
