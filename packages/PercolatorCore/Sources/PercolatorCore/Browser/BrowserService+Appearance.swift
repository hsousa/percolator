import Foundation
import os
import PercolatorProtocol

private let appearanceLogger = Logger(subsystem: "dev.percolator.daemon", category: "browser-appearance")

extension BrowserService {
    /// `browser.setAppearance` (v79): stores the override (`StateStore.setBrowserAppearance`: unknown tab `notFound`, archived
    /// `invalidRequest`), then queues the apply to the tab's page and answers without waiting for it (a hung or relaunching host would hold the answer until the host request times out). A failed apply is logged, never the request's failure.
    func setAppearance(_ params: BrowserSetAppearanceParams) async throws {
        try await store.setBrowserAppearance(params)
        enqueueAppearance(params.tabID, onlyWhenSet: false)
    }

    /// The page's media override as the host's `appearance` op (the person path: never `cdp`, which would make the host and
    /// `BrowserHostClient` treat the tab as agent-driven). "" clears the override (system).
    static func appearanceRequest(tab: BrowserTabID, appearance: BrowserAppearance?) -> BrowserHostRequest {
        BrowserHostRequest(op: BrowserHostOp.appearance, tab: tab.local, args: ["scheme": appearance?.rawValue ?? ""])
    }

    /// Queues one apply for the tab behind its earlier ones (sends never reorder; each reads the stored appearance at its
    /// turn, so the newest value wins). `onlyWhenSet`: a page context event applies only a non-nil override (nothing to
    /// restore otherwise); a `browser.setAppearance` also sends the clearing value.
    @discardableResult
    func enqueueAppearance(_ id: BrowserTabID, onlyWhenSet: Bool) -> Task<Void, Never> {
        let previous = appearanceTails[id]?.task
        nextAppearanceTail += 1
        let token = nextAppearanceTail
        let task = Task {
            await previous?.value
            await self.sendAppearance(id, onlyWhenSet: onlyWhenSet)
            self.appearanceSent(id, token: token)
        }
        appearanceTails[id] = (token, task)
        return task
    }

    private func appearanceSent(_ id: BrowserTabID, token: Int) {
        if appearanceTails[id]?.token == token { appearanceTails[id] = nil }
    }

    private func sendAppearance(_ id: BrowserTabID, onlyWhenSet: Bool) async {
        guard !stopped, !Task.isCancelled, let client, hostTabs[id] != nil else { return }
        // A tab closed or archived since it was queued has nothing to apply to.
        guard let tab = await store.session(containingBrowserTab: id)?.browserTabs?.first(where: { $0.id == id }) else { return }
        if onlyWhenSet, tab.appearance == nil { return }
        do {
            _ = try await client.send(Self.appearanceRequest(tab: id, appearance: tab.appearance))
        } catch {
            // An older running host answers `unknownOp`: logged like any failure, the stored value is applied by the replacement.
            appearanceLogger.error("applying the appearance of a browser tab failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Test seam: waits for every queued apply to finish.
    func appearanceIdle() async {
        while let tail = appearanceTails.values.first?.task { await tail.value }
    }
}
