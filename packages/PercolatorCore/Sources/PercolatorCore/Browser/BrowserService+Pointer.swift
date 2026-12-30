import PercolatorProtocol

/// Where an agent acts, shown on the page (#1682): each clicking or scrolling call names its place, clients draw a cursor there.
extension BrowserService {
    /// Sends `pointer` to the clients showing the page. A move to a new place then waits while their cursor gets there, so the
    /// person sees it before the page reacts; with no client showing the page nothing is sent and nothing waits.
    func show(_ pointer: BrowserAgentPointer, on id: BrowserTabID, in session: SessionID) async throws {
        guard await isPageShown(id) else {
            pointers[id] = nil
            return
        }
        let isThere = pointers[id].map { $0.isNear(pointer) } ?? false
        pointers[id] = pointer
        await store.publishNotice(.browserAgentPointer(BrowserAgentPointerEvent(sessionID: session, tabID: id, pointer: pointer)))
        guard pointer.kind == .move, !isThere else { return }
        waitedForCursor.insert(id)
        try await clock.sleep(for: BrowserAgentPointer.arrival)
    }

    /// Some client draws the page now: on this Mac, or as video.
    private func isPageShown(_ id: BrowserTabID) async -> Bool {
        if isViewed(id) { return true }
        return await media?.isWatched(id, surface: .page) == true
    }
}
