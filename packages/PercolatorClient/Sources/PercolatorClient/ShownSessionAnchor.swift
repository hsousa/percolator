import PercolatorProtocol

/// What an app watches to expand a shown session's collapsed group and project
/// (`ClientSceneState.expandGroup(containing:)`): it changes when the selection does, or when the selected session
/// arrives after it (a restored selection), never on a collapse, so a person's collapse stays.
public struct ShownSessionAnchor: Equatable, Sendable {
    public let session: SessionID?
    /// The store has the selected session.
    public let resolved: Bool

    public init(selected: SessionID?, isKnown: (SessionID) -> Bool) {
        session = selected
        resolved = selected.map(isKnown) ?? false
    }
}
