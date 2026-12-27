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

/// What an app watches to expand the collapsed group of a selected project, never the project itself (#892): it changes
/// when the selection does, or when the project joins a group after it (Add Project into a group), never on a collapse.
public struct ShownProjectAnchor: Equatable, Sendable {
    public let project: ProjectID?
    /// The group the project is in; nil at the top level.
    public let group: GroupID?

    public init(selected: ProjectID?, in layout: SidebarLayout) {
        project = selected
        group = selected.flatMap { selected in
            layout.entries.lazy.compactMap { entry -> GroupID? in
                if case .group(let group) = entry, group.projectIDs.contains(selected) { group.id } else { nil }
            }.first
        }
    }
}
