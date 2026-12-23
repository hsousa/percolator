import Observation
import PercolatorClient
import PercolatorProtocol

extension SceneModel {
    /// The daemon closed `surface` (#1535): it stays in `closingTabs` until `store`'s copy of the session drops it, since the
    /// answer may come before the session's event.
    func finishClosing(_ surface: Surface, in id: SessionID, store: DaemonStore) {
        let layouts = Observations { [weak store] in store?.session(id)?.effectiveLayout }
        Task { [weak self] in
            for await layout in layouts {
                guard let self, closingTabs[id]?.contains(surface) == true else { return }
                if layout?.region(of: surface) == nil { return didClose(surface, in: id) }
            }
        }
    }

    /// `surface` is no longer on its way out: gone, refused, or open again.
    func didClose(_ surface: Surface, in id: SessionID) {
        closingTabs[id]?.remove(surface)
        if closingTabs[id]?.isEmpty == true { closingTabs[id] = nil }
    }
}
