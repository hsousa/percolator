import Foundation
import os
import PercolatorProtocol

private let sleepLogger = Logger(subsystem: "dev.percolator.daemon", category: "browser-sleep")

/// Hidden tabs sleep (#1666, ADR 0070): the host tab goes, the `BrowserTab` stays (`asleep`), and the next request that
/// needs the page makes the host tab again with its history. A tab is put to sleep only when nobody uses it by every
/// check here AND the host says the page holds nothing the person would lose; any doubt keeps it awake.
extension BrowserService {
    /// What sleeping needs from outside; a service without it (tests, no host app) never puts a tab to sleep.
    struct Sleeping: Sendable {
        /// The host setting `browser.sleepTabs`, read per pass.
        var isOn: @Sendable () -> Bool
        /// What the pages may use together (`BrowserSleepPolicy.memoryBudget`), read per pass; nil = no limit.
        var memoryBudget: @Sendable () -> UInt64?
        var memory: any BrowserMemorySource
        var history: BrowserHistoryStore
    }

    struct SleepState {
        /// When each loaded tab was last shown or used by the person, and by an agent (`uptime`).
        var seen: [BrowserTabID: Duration] = [:]
        var agentUsed: [BrowserTabID: Duration] = [:]
        /// Requests running on a tab.
        var active: [BrowserTabID: Int] = [:]
        var pages: [BrowserTabID: BrowserHistoryStore.Entry] = [:]
        /// Tabs put to sleep and not loaded since.
        var asleep: Set<BrowserTabID> = []
        /// The last view of each sleeping tab, oldest first. In memory only: a page's content is private.
        var pictures: [(id: BrowserTabID, data: Data)] = []
        /// Tabs loading after a sleep; the task ends with the load, or after `wakeLimit`.
        var waking: [BrowserTabID: Task<Void, Never>] = [:]
        var running: Task<Void, Never>?
        var queued: Task<Void, Never>?
        var ticker: Task<Void, Never>?
    }

    // MARK: Use

    func beganUse(_ id: BrowserTabID) { sleep.active[id, default: 0] += 1 }

    func endedUse(_ id: BrowserTabID, origin: BrowserNavigationOrigin) {
        let left = (sleep.active[id] ?? 1) - 1
        sleep.active[id] = left > 0 ? left : nil
        guard hostTabs[id] != nil else { return }
        if origin == .agent { sleep.agentUsed[id] = uptime() } else { touch(id) }
    }

    /// The person sees or uses the tab now.
    func touch(_ id: BrowserTabID) {
        if hostTabs[id] != nil { sleep.seen[id] = uptime() }
    }

    private func isShown(_ id: BrowserTabID) -> Bool {
        isViewed(id) || surfaceViewers[id] != nil || inspectors[id] != nil || nativePendingCount(id) > 0
    }

    /// How long nobody has used the loaded tab; nil while someone does.
    private func hiddenFor(_ id: BrowserTabID) -> Duration? {
        guard hostTabs[id] != nil, !isShown(id), sleep.active[id] == nil, cdpLanes[id] == nil else { return nil }
        let now = uptime()
        if let used = sleep.agentUsed[id], now - used < BrowserSleepPolicy.agentHold { return nil }
        return now - (sleep.seen[id] ?? now)
    }

    /// The tab as a candidate, nil when it must stay awake. Reads other actors first, this one's state last with no await
    /// after it: the caller may act on the answer at once.
    private func candidate(_ id: BrowserTabID) async -> BrowserSleepPolicy.Candidate? {
        if await media?.isWatched(id) == true { touch(id) }
        guard let tab = try? await liveTab(id).tab, tab.keepAwake != true else { return nil }
        if isShown(id) { touch(id) }
        return hiddenFor(id).map { .init(id: id, hiddenFor: $0, isLocal: BrowserSleepPolicy.isLocalPage(tab.url)) }
    }

    // MARK: Passes

    /// The next pass; calls before it starts share it. Passes never overlap.
    @discardableResult
    func scheduleSleepPass() -> Task<Void, Never> {
        if let queued = sleep.queued { return queued }
        let running = sleep.running
        let task = Task {
            await running?.value
            self.sleep.running = self.sleep.queued
            self.sleep.queued = nil
            await self.sleepPass()
        }
        sleep.queued = task
        return task
    }

    func startSleepTicker() {
        guard sleeping != nil, sleep.ticker == nil else { return }
        sleep.ticker = Task {
            while (try? await self.clock.sleep(for: BrowserSleepPolicy.interval)) != nil {
                await self.scheduleSleepPass().value
                await self.backgroundPass()
            }
        }
    }

    func stopSleeping() {
        for task in [sleep.ticker, sleep.running, sleep.queued] + sleep.waking.values.map(Optional.some) { task?.cancel() }
        sleep = SleepState()
    }

    private func sleepPass() async {
        guard !stopped, let sleeping, sleeping.isOn(), hostLaunch != nil, !hostTabs.isEmpty else { return }
        var kept: Set<BrowserTabID> = []
        for reason in BrowserSleepPolicy.Reason.allCases {
            if reason == .pressure, !sleeping.memory.isUnderPressure() { continue }
            var candidates: [BrowserSleepPolicy.Candidate] = []
            for id in Array(hostTabs.keys) where !kept.contains(id) {
                if let candidate = await candidate(id) { candidates.append(candidate) }
            }
            let order = BrowserSleepPolicy.order(candidates, for: reason)
            if reason == .memory {
                guard !order.isEmpty, let budget = sleeping.memoryBudget(), await sleeping.memory.pageBytes() > budget else { continue }
            }
            for id in order {
                if stopped || Task.isCancelled { return }
                if reason == .tabs, loadedTabs <= BrowserSleepPolicy.loadedTabs { break }
                guard await putToSleep(id, for: reason) else {
                    kept.insert(id)
                    continue
                }
                // One a pass: its memory comes back only once its process ended.
                if reason == .memory { break }
            }
        }
    }

    /// Tabs still awake that nobody uses stop drawing (#1667), whatever `browser.sleepTabs` says and local pages too. Asked
    /// again each pass, so nothing here tracks which are in the background; the host ends it on any use and refuses it
    /// for a page in use, so a use during this pass wins. A page kept awake must go on as if shown (some pause themselves).
    func backgroundPass() async {
        guard let client, let launch = hostLaunch else { return }
        for id in Array(hostTabs.keys) {
            guard !stopped, !Task.isCancelled else { return }
            let request: BrowserHostRequest
            if (try? await liveTab(id))?.tab.keepAwake == true {
                request = .background(tab: id.local, on: false)
            } else if let hidden = await candidate(id)?.hiddenFor, hidden >= BrowserSleepPolicy.backgroundAfter {
                request = .background(tab: id.local, on: true)
            } else {
                continue
            }
            _ = try? await client.sendToRunningHost(request, launch: launch)
        }
    }

    /// Keep Awake was turned on: the page goes on at once, not with the next pass.
    func endBackground(_ id: BrowserTabID) async {
        guard hostTabs[id] != nil, let client, let launch = hostLaunch else { return }
        _ = try? await client.sendToRunningHost(.background(tab: id.local, on: false), launch: launch)
    }

    /// True once the tab sleeps.
    private func putToSleep(_ id: BrowserTabID, for reason: BrowserSleepPolicy.Reason) async -> Bool {
        guard let client, let sleeping, let launch = hostLaunch,
              let check = try? await client.sendToRunningHost(.sleepCheck(tab: id.local), launch: launch)?.result,
              check["input"] == "0", check["media"] == "0", check["post"] == "0" else { return false }
        let picture = try? await client.sendToRunningHost(.capture(tab: id.local, jpeg: true), launch: launch)
        let bytes = await sleeping.memory.pageBytes()
        guard let info = await client.tabs.first(where: { $0.id == id.local }),
              // Everything may have changed meanwhile. Nothing is awaited between this and the tab's end (`forget`).
              let now = await candidate(id), BrowserSleepPolicy.maySleep(now, for: reason), hostLaunch == launch,
              let session = hostTabs[id] else { return false }
        let known = sleep.pages[id]?.page.origin
        let page = BrowserPageHistory(url: info.url, back: info.back, forward: info.forward,
                                      origin: known == .agent || info.origin == .agent ? .agent : .person)
        remember(page, of: id, in: session)
        if let data = (picture?.result).flatMap(BrowserPageCapture.init(hostResult:))?.data, data.count <= BrowserSleepPolicy.maxPictureBytes {
            dropPicture(id)
            sleep.pictures.append((id, data))
            if sleep.pictures.count > BrowserSleepPolicy.maxPictures { sleep.pictures.removeFirst() }
        }
        // Never the page's address or title: they are private.
        sleepLogger.notice("""
            tab \(id.local, privacy: .public) sleeps: \(String(describing: reason), privacy: .public), \
            hidden \(now.hiddenFor.components.seconds, privacy: .public) s, \(self.loadedTabs, privacy: .public) loaded, \
            pages \(bytes >> 20, privacy: .public) MB
            """)
        await forget(id, destroy: true, asleep: page)
        return true
    }

    // MARK: Waking

    /// The page a new host tab loads: the tab's history with `target` (nil: its own address) as the shown page. An agent's
    /// page stays under the agent's rules whoever wakes it; a request's own target is under the requester's.
    func pageToLoad(_ tab: BrowserTab, target: String?, origin: BrowserNavigationOrigin) -> BrowserPageHistory {
        guard let saved = sleep.pages[tab.id]?.page else { return BrowserPageHistory(url: target ?? tab.url, origin: origin) }
        let title = saved.url == tab.url ? tab.title : nil
        var page = saved.moving(to: tab.url, title: nil).moving(to: target ?? tab.url, title: title)
        page.origin = target == nil && saved.origin == .agent ? .agent : origin
        return page
    }

    /// The host makes the tab again: agents wait for its load (`pageLoaded`).
    func beganWaking(_ id: BrowserTabID) {
        sleepLogger.notice("tab \(id.local, privacy: .public) wakes, \(self.loadedTabs, privacy: .public) loaded")
        sleep.waking[id]?.cancel()
        sleep.waking[id] = Task {
            guard (try? await self.clock.sleep(for: BrowserSleepPolicy.wakeLimit)) != nil else { return }
            self.sleep.waking[id] = nil
        }
    }

    func endedWaking(_ id: BrowserTabID) { sleep.waking.removeValue(forKey: id)?.cancel() }

    /// Returns once a page that was asleep finished loading (or `wakeLimit` passed); at once for any other.
    func pageLoaded(_ id: BrowserTabID) async { await sleep.waking[id]?.value }

    /// The last view of the sleeping tab, nil when none is kept.
    func sleepPicture(_ id: BrowserTabID) async throws -> Data? {
        _ = try await liveTab(id)
        return sleep.pictures.first { $0.id == id }?.data
    }

    func dropPicture(_ id: BrowserTabID) { sleep.pictures.removeAll { $0.id == id } }

    // MARK: History

    /// The host's `history` event, or a new address of the shown page.
    func foldHistory(_ id: BrowserTabID, url: String, event: BrowserHostEvent) {
        guard sleeping != nil, let session = hostTabs[id] else { return }
        var page = sleep.pages[id]?.page ?? BrowserPageHistory(url: url)
        page.url = url
        if event.event == BrowserHostEventName.history {
            page.back = event.data["back"] ?? BrowserPageHistory.none
            page.forward = event.data["forward"] ?? BrowserPageHistory.none
            page.origin = event.data["origin"] == "agent" ? .agent : .person
        }
        remember(page, of: id, in: session)
    }

    private func remember(_ page: BrowserPageHistory, of id: BrowserTabID, in session: SessionID) {
        let entry = BrowserHistoryStore.Entry(session: session, page: page)
        guard sleep.pages[id] != entry else { return }
        sleep.pages[id] = entry
        sleeping?.history.save(entry, of: id)
    }

    /// At start: the saved histories. `reconcile` drops those of tabs that are gone.
    func loadHistory() {
        if let sleeping { sleep.pages = sleeping.history.load() }
    }

    /// Forgets the history and picture of tabs their session no longer holds (all sessions, or `session`). An archived
    /// session keeps its tabs, so their history too.
    func dropGonePages(in session: SessionID? = nil) async {
        let entries = sleep.pages.filter { session == nil || $0.value.session == session }
        for (session, ids) in Dictionary(grouping: entries.keys, by: { entries[$0]?.session }) {
            guard let session else { continue }
            let tabs = await store.session(session)
            let held = Set(tabs?.browserTabs?.map(\.id) ?? [])
            for id in ids where !held.contains(id) {
                sleep.pages[id] = nil
                sleeping?.history.remove(id)
            }
            for id in ids where !held.contains(id) || tabs?.status == .archived {
                sleep.asleep.remove(id)
                dropPicture(id)
            }
        }
    }
}
