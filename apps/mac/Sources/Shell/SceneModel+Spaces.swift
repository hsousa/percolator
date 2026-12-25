import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// The window's space (#1580). The rules are Client's (`ClientSceneState+Spaces`); `store` is the shown host's.
extension SceneModel {
    /// The space the sidebar lists; nil = a daemon without spaces: every project.
    func shownSpace(in layout: SidebarLayout) -> SpaceID? {
        // Observes the stored choice alone, not every `state` write.
        _ = storedSpace
        return unobservedState.shownSpace(in: layout)
    }

    /// Where a project added to `group` (nil: to none) goes: its group's space, so that it never lands in another first,
    /// else the shown one. Nil: a daemon without spaces.
    func spaceForNewProject(in group: GroupID?, store: DaemonStore) -> SpaceID? {
        guard store.supportsSpaces else { return nil }
        let layout = store.sidebar
        let entry = layout.entries.first { if case .group(let entry) = $0 { entry.id == group } else { false } }
        return entry.flatMap(layout.space(of:)) ?? shownSpace(in: layout)
    }

    /// The person picked `id`: its last session or project comes back. One the mirror doesn't have yet (just created: the
    /// answer can beat the `sidebar` event) shows once it is there.
    func showSpace(_ id: SpaceID, in store: DaemonStore) {
        if landingSpace != nil { landingSpace = nil }
        guard store.sidebar.spaces.contains(where: { $0.id == id }) else {
            awaitedSpace = id
            return
        }
        awaitedSpace = nil
        var next = unobservedState
        next.showSpace(id, in: store.sidebar, project: { store.session($0)?.projectID }, isLive: { store.isLive($0) })
        state = next
    }

    /// A swipe or a mouse button over the sidebar (#1581): the space `step` places on, none past an end.
    func showAdjacentSpace(_ step: Int, in store: DaemonStore) {
        let layout = store.sidebar
        // From where a swipe is landing.
        var from = unobservedState
        if let landingSpace { from.showSpace(landingSpace, in: layout, project: { _ in nil }, isLive: { _ in false }) }
        if let id = from.adjacentSpace(step, in: layout) { showSpace(id, in: store) } else { landSpace(in: store) }
    }

    /// The slide a swipe left has arrived: its space shows, unless another switch came first.
    func landSpace(in store: DaemonStore) {
        if let landingSpace { showSpace(landingSpace, in: store) }
    }

    /// After every change of selection, and once the selected session is in the mirror: the sidebar lists what is open.
    func showSpaceOfSelection(in store: DaemonStore) {
        if landingSpace != nil { landingSpace = nil }
        var next = unobservedState
        next.showSpaceOfSelection(in: store.sidebar) { store.session($0)?.projectID }
        state = next
    }

    /// The shown host's layout replaced `old` (nil: the first since the window shows it).
    func spacesChanged(in store: DaemonStore, was old: SidebarLayout?) {
        state = unobservedState.reconciled(withSpacesOf: store.sidebar, was: old) { store.session($0)?.projectID }
        if let id = landingSpace, !store.sidebar.spaces.contains(where: { $0.id == id }) { landingSpace = nil }
        if spaceForm?.isStale(in: store.sidebar) == true { spaceForm = nil }
        // Gone, or the last one now.
        if let id = removingSpace, RemoveSpaceConfirmation(space: id, store: store) == nil { removingSpace = nil }
        if let awaitedSpace { showSpace(awaitedSpace, in: store) }
    }

    /// Remove Space…: asks what happens to its projects; without any it goes at once.
    func requestRemoveSpace(_ id: SpaceID, in store: DaemonStore) {
        guard let confirmation = RemoveSpaceConfirmation(space: id, store: store) else { return }
        guard !confirmation.asks else { return removingSpace = id }
        Task { await removeSpace(confirmation, choice: .move(into: confirmation.defaultDestination), in: store) }
    }

    /// Closes the question first: it can't be answered twice. What couldn't go shows in the window's alert.
    func removeSpace(_ confirmation: RemoveSpaceConfirmation, choice: RemoveSpaceFlow.Choice, in store: DaemonStore) async {
        removingSpace = nil
        if case .failed(let text) = await RemoveSpaceFlow.remove(confirmation, choice: choice, store: store) { errorMessage = text }
    }
}
