import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the New Group / Rename Group sheet does (#304).
public struct GroupNameRequest: Identifiable, Hashable {
    public enum Mode: Hashable {
        /// A new group, moving `project` into it when one is given.
        case create(project: ProjectID?)
        /// Renames group `id`, which is called `current` now.
        case rename(GroupID, current: String)
    }

    public let id = UUID()
    public let mode: Mode

    public init(mode: Mode) { self.mode = mode }

    /// True once what it names is gone (removed here or by another client): a rename's group, or the project a create
    /// would move in. The sheet then closes instead of sending a request the daemon refuses.
    public func isStale(groups: [GroupID], projects: [ProjectID]) -> Bool {
        switch mode {
        case .create(let project): project.map { !projects.contains($0) } ?? false
        case .rename(let group, _): !groups.contains(group)
        }
    }
}

/// The New Group / Rename Group name rules (#304), mirroring the daemon's: a name is trimmed, may not be empty, and may
/// not equal another group's name ignoring case (a rename may keep its own name in another case). Pure.
public enum GroupNameRules {
    public enum Problem: Equatable {
        case empty
        case duplicate
    }

    /// The groups' names in `layout`.
    public static func names(in layout: SidebarLayout, excluding excluded: GroupID? = nil) -> [String] {
        layout.entries.compactMap { entry in
            if case .group(let group) = entry, group.id != excluded { group.name } else { nil }
        }
    }

    /// Why `name` can't be used, nil when it can. `existing` are the other groups' names.
    public static func problem(_ name: String, existing: [String]) -> Problem? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        let key = trimmed.lowercased()
        return existing.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key } ? .duplicate : nil
    }

    /// The inline message for `problem`; an empty name says nothing until the field was edited (`edited`).
    public static func message(for problem: Problem?, edited: Bool) -> String? {
        switch problem {
        case .empty: edited ? String(localized: "Enter a name for the group.", bundle: #bundle) : nil
        case .duplicate: String(localized: "A group with this name already exists.", bundle: #bundle)
        case nil: nil
        }
    }

    /// The top-level index a new group containing `project` takes: where the project (or its group) is now; nil = the end.
    ///
    /// `layout` is the daemon's effective layout; the op indexes the manual order. Under Manual they agree. Under
    /// Alphabetical group entries keep their manual slots, so a grouped project's index (its group's) is exact and the new
    /// group lands right before that group. A loose project's manual slot is unknown here (the daemon sends only the
    /// sorted layout): the new group still shows in the slot the project showed in (groups keep their slots), but a group
    /// between the project's manual and shown slot moves by one. Accepted: nothing is lost or misfiled.
    public static func insertionIndex(for project: ProjectID?, in layout: SidebarLayout) -> Int? {
        guard let project else { return nil }
        return layout.entries.firstIndex { entry in
            switch entry {
            case .project(let id): id == project
            case .group(let group): group.projectIDs.contains(project)
            }
        }
    }
}

extension GroupNameRules {
    /// Sends the sheet's request with `name` (trimmed): a create (moving its project in, at that project's place) or a
    /// rename. Both apps' sheets save through it; a refusal throws the daemon's error. `space` (#1580): where an empty new
    /// group goes; one made around a project stays in the project's.
    @MainActor public static func save(_ request: GroupNameRequest, name: String, space: SpaceID? = nil, store: DaemonStore) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch request.mode {
        case .create(let project):
            let index = insertionIndex(for: project, in: store.sidebar)
            _ = try await store.createGroup(name: trimmed, containing: project.map { [$0] } ?? [], at: index, in: project == nil ? space : nil)
        case .rename(let id, _):
            _ = try await store.applySidebar([.renameGroup(id, name: trimmed)])
        }
    }
}
