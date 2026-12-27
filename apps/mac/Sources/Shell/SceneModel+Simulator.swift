import Observation
import PercolatorClient
import PercolatorProtocol

extension SceneModel {
    /// Selects and focuses `id`'s simulator tab on the device `udid` once `store` has it (a link may arrive before the
    /// app is connected, or before the session event with the new tab); gives up if another session is selected first.
    func showSimulatorTab(on udid: String, session id: SessionID, in store: DaemonStore) {
        simulatorWait?.cancel()
        let sessions = Observations { [weak store] in store?.session(id) }
        simulatorWait = Task { [weak self] in
            for await session in sessions {
                guard let self, !Task.isCancelled, selectedSessionID == id || session.map(shows) == true else { return }
                guard let session,
                      let tab = session.simulatorTabs?.first(where: { $0.udid?.caseInsensitiveCompare(udid) == .orderedSame })
                else { continue }
                let surface = Surface.simulator(tab.id)
                willOpen(surface, in: session.effectiveLayout.openingRegion(for: surface), session: id)
                return
            }
        }
    }
}
