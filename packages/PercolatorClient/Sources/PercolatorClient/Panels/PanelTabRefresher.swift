/// The tab menu's Refresh (#1539), of a tab shown or not: the tab's shared model runs it as the person's and is held until
/// the run ends, so the tab shows it going; then it goes warm only where there is room (another tab's selection and typed
/// values are never dropped for it). One per host.
@MainActor
public final class PanelTabRefresher {
    private let tabs: PanelTabModelRegistry
    private var holds: [Int: (key: PanelTabKey, end: Task<Void, Never>)] = [:]
    private var nextHold = 0

    public init(tabs: PanelTabModelRegistry) {
        self.tabs = tabs
    }

    /// Throws the daemon's refusal.
    public func refresh(_ key: PanelTabKey) async throws {
        let model = tabs.acquire(key)
        let hadTab = model.tab != nil
        do {
            try await model.refreshThrowing()
        } catch {
            tabs.release(key, evicting: false)
            throw error
        }
        nextHold += 1
        let hold = nextHold
        holds[hold] = (key, Task { [weak self] in
            await model.ownRunEnds(hadTab: hadTab)
            self?.letGo(hold)
        })
    }

    private func letGo(_ hold: Int) {
        guard let held = holds.removeValue(forKey: hold) else { return }
        held.end.cancel()
        tabs.release(held.key, evicting: false)
    }

    /// Lets go of every tab still held (the host stopped), before the registry's `stopWarm()`.
    public func stop() {
        for hold in Array(holds.keys) { letGo(hold) }
    }
}
