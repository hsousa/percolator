import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A scene's space sheets and the space it waits for (#1582), always the shown host's; presented by `ShellView`.
@MainActor @Observable final class SpacePrompts {
    enum Sheet: Identifiable, Hashable {
        case form(SpaceFormRequest)
        case remove(SpaceID)
        var id: Self { self }
    }

    var sheet: Sheet?
    /// A space to show once the mirror has it: a create's answer can beat the `sidebar` event.
    @ObservationIgnored private(set) var awaited: SpaceID?
    /// The space a swipe let go for, shown once the list's slide is there. Any other switch meanwhile drops it.
    private(set) var landing: SpaceID?
    /// The answered Remove Space questions while they are carried out: kept here, not in the sheet, which may close and
    /// open again meanwhile. One at a time per space (their ids name the host); another space's doesn't wait.
    private(set) var removals: [SpaceID: RemoveSpaceConfirmation] = [:]
    /// Why the space of the sheet that is up was kept.
    private(set) var removalError: String?

    /// Another host shows, or something else takes the screen.
    func clear() {
        sheet = nil
        awaited = nil
        dropLanding()
    }

    /// The fingers let go for `id`; `land` follows.
    func willLand(on id: SpaceID) { landing = id }

    /// Something else decides the space.
    func dropLanding() {
        if landing != nil { landing = nil }
    }

    /// The slide a swipe left has arrived: its space shows, unless another switch came first.
    /// `landing` stays until the list shows it (`shows`): the scene's change arrives there later, and with neither the
    /// list would start back to the old space.
    func land(in store: DaemonStore, scene: inout ClientSceneState, restoring: Bool) {
        guard let landing else { return }
        let before = scene.shownSpace(in: store.sidebar)
        pick(landing, in: store, scene: &scene, restoring: restoring)
        // Nothing will change on screen (shown already, or gone).
        if scene.shownSpace(in: store.sidebar) == before { dropLanding() }
    }

    /// The list is on `space` now.
    func shows(_ space: SpaceID?) {
        if landing == space { dropLanding() }
    }

    /// The person picked `id` (`ClientSceneState.showSpace`).
    func show(_ id: SpaceID, in store: DaemonStore, scene: inout ClientSceneState, restoring: Bool) {
        dropLanding()
        pick(id, in: store, scene: &scene, restoring: restoring)
    }

    private func pick(_ id: SpaceID, in store: DaemonStore, scene: inout ClientSceneState, restoring: Bool) {
        guard store.sidebar.spaces.contains(where: { $0.id == id }) else {
            awaited = id
            return
        }
        awaited = nil
        scene.showSpace(
            id, in: store.sidebar, restoring: restoring, project: { store.session($0)?.projectID }, isLive: { store.isLive($0) })
    }

    /// `request` was saved: its form closes and a new space shows. Cancelled or replaced meanwhile: nothing changes.
    func saved(
        _ request: SpaceFormRequest, created: SpaceID?, in store: DaemonStore, scene: inout ClientSceneState, restoring: Bool
    ) {
        guard sheet == .form(request) else { return }
        sheet = nil
        if let created { show(created, in: store, scene: &scene, restoring: restoring) }
    }

    /// The connected host's layout replaced `old` (nil: the first since the scene shows it).
    func layoutChanged(in store: DaemonStore, was old: SidebarLayout?, scene: inout ClientSceneState, restoring: Bool) {
        scene = scene.reconciled(withSpacesOf: store.sidebar, was: old) { store.session($0)?.projectID }
        if let landing, !store.sidebar.spaces.contains(where: { $0.id == landing }) { dropLanding() }
        switch sheet {
        case .form(let request)? where request.isStale(in: store.sidebar): sheet = nil
        // Gone, or the last one now.
        case .remove(let id)? where RemoveSpaceConfirmation(space: id, store: store) == nil: sheet = nil
        default: break
        }
        if let awaited { show(awaited, in: store, scene: &scene, restoring: restoring) }
    }

    /// Remove Space…: asks what happens to its projects; without any it goes at once.
    func requestRemove(_ id: SpaceID, in store: DaemonStore, showError: @escaping @MainActor (String) -> Void) {
        guard let confirmation = RemoveSpaceConfirmation(space: id, store: store) else { return }
        guard !confirmation.asks else {
            removalError = nil
            return sheet = .remove(id)
        }
        Task { await remove(confirmation, choice: .move(into: confirmation.defaultDestination), in: store, showError: showError) }
    }

    /// Carries the answer out; the sheet stays until the space is gone. A refusal shows in it, else through `showError`.
    func remove(
        _ confirmation: RemoveSpaceConfirmation, choice: RemoveSpaceFlow.Choice, in store: DaemonStore,
        showError: @MainActor (String) -> Void
    ) async {
        let space = confirmation.space.id
        guard removals[space] == nil else { return }
        removals[space] = confirmation
        if sheet == .remove(space) { removalError = nil }
        let outcome = await RemoveSpaceFlow.remove(confirmation, choice: choice, store: store)
        removals[space] = nil
        let isUp = sheet == .remove(space)
        if case .failed(let text) = outcome {
            if isUp { removalError = text } else { showError(text) }
        } else if isUp {
            sheet = nil
        }
    }
}

/// Keeps the scene's space on what is open (#1582, the Mac's `SpaceFollower`): after every change of selection
/// (notifications, links and the palette included), when the selected session first appears, and when the layout changes.
struct SpaceFollower: View {
    let host: HostConnection?
    @Binding var scene: ClientSceneState
    let spaces: SpacePrompts
    let restoring: Bool
    /// The last connected layout, and the store it is of: a reconnect compares with it, another host doesn't.
    @State private var last: Watch?

    private struct Watch: Equatable {
        let store: ObjectIdentifier
        let layout: SidebarLayout
        let isConnected: Bool

        @MainActor init(_ store: DaemonStore) {
            self.store = ObjectIdentifier(store)
            layout = store.sidebar
            if case .connected = store.connection { isConnected = true } else { isConnected = false }
        }
    }

    private struct Anchor: Equatable {
        let host: HostRef?
        let selection: SceneSelection?
        let isKnown: Bool
    }

    private var anchor: Anchor {
        let selection = scene.selection
        let known = if case .session(let id)? = selection { host?.store.session(id) != nil } else { true }
        return Anchor(host: host?.ref, selection: selection, isKnown: known)
    }

    var body: some View {
        Color.clear
            .onChange(of: host.map { Watch($0.store) }, initial: true) { _, watch in
                guard let watch, watch.isConnected, let store = host?.store else { return }
                var next = scene
                spaces.layoutChanged(in: store, was: last?.store == watch.store ? last?.layout : nil, scene: &next, restoring: restoring)
                if next != scene { scene = next }
                last = watch
            }
            .onChange(of: anchor, initial: true) { _, anchor in
                guard anchor.isKnown, let store = host?.store else { return }
                spaces.dropLanding()
                var next = scene
                next.showSpaceOfSelection(in: store.sidebar) { store.session($0)?.projectID }
                if next != scene { scene = next }
            }
    }
}
