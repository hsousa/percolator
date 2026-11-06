import Foundation
import PercolatorProtocol

// MARK: Sidebar layout (#304); the mirror itself is written by `DaemonStore.setSidebar`.

extension DaemonStore {
    /// Sends one atomic batch of sidebar ops (`sidebar.apply`) and returns the daemon's new layout; the mirror changes
    /// only when its `sidebar` event arrives.
    ///
    /// Calls are sent one at a time, each after the previous one was answered (the daemon runs a connection's requests
    /// concurrently, so two quick drags could otherwise be applied in the other order); an earlier failure doesn't block later calls.
    @discardableResult
    public func applySidebar(_ ops: [SidebarOp]) async throws -> SidebarLayout {
        let previous = sidebarTail
        let call = Task { () -> Result<Response, any Error> in
            await previous?.value
            do { return .success(try await send(.sidebarApply(SidebarApplyParams(ops: ops)))) } catch { return .failure(error) }
        }
        sidebarTail = Task { _ = await call.value }
        guard case .sidebarLayout(let layout) = try await call.value.get() else { throw ClientError.unexpectedResponse }
        return layout
    }

    /// Creates a group named `name` holding `projects` (moved from wherever they are) at top-level `index` (nil = last)
    /// and returns its id, generated here on this store's host. Throws `connectionClosed` before the first Welcome.
    @discardableResult
    public func createGroup(name: String, containing projects: [ProjectID] = [], at index: Int? = nil) async throws -> GroupID {
        guard let hostID else { throw ClientError.connectionClosed }
        let id = GroupID(host: hostID)
        try await applySidebar([.createGroup(id, name: name, index: index ?? sidebar.entries.count, projectIDs: projects)])
        return id
    }

    /// `layout` without `id`: its top-level entry, group membership and session order go (the daemon prunes alike).
    static func pruned(_ layout: SidebarLayout, removing id: ProjectID) -> SidebarLayout {
        var result = layout
        result.entries = layout.entries.compactMap { entry in
            switch entry {
            case .project(let project): return project == id ? nil : entry
            case .group(var group):
                group.projectIDs.removeAll { $0 == id }
                return .group(group)
            }
        }
        result.sessionOrder[id] = nil
        return result
    }
}
