import PercolatorProtocol

/// The Home tab's refused restores, one text per session (shown inline on that session's history row). A session's
/// text goes once a restore of it starts again or succeeds, or once it leaves the history.
public struct HomeRestoreErrors: Equatable, Sendable {
    private var texts: [SessionID: String] = [:]

    public init() {}

    public subscript(id: SessionID) -> String? { texts[id] }
    public var isEmpty: Bool { texts.isEmpty }

    /// Restores of `ids` start: their earlier refusals no longer apply.
    public mutating func start(_ ids: some Sequence<SessionID>) {
        for id in ids { texts[id] = nil }
    }

    /// A restore of `id` ended: `failure` is the refusal's text, nil on success.
    public mutating func finish(_ id: SessionID, failure: String?) {
        texts[id] = failure
    }

    /// Drops the texts of sessions no longer in the history (restored elsewhere, deleted).
    public mutating func keep(only ids: Set<SessionID>) {
        texts = texts.filter { ids.contains($0.key) }
    }
}
