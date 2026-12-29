import Foundation
import Observation
import PercolatorProtocol

/// Find in one tab's page: the bar's text and what the page answered. One request at a time, the newest wanted next.
@MainActor @Observable public final class BrowserFindModel {
    public typealias Find = @MainActor (_ text: String, _ back: Bool) async throws -> BrowserFound

    public private(set) var isShown = false
    public private(set) var text = ""
    /// Nil: nothing asked yet, or the page changed since.
    public private(set) var found: BrowserFound?
    /// +1: the field takes the keys.
    public private(set) var fieldFocusRequests = 0
    /// +1: the page takes them back.
    public private(set) var pageFocusRequests = 0

    private struct Ask: Equatable {
        var text: String
        var back: Bool
        /// Asked by a step: sent also when the page already searches for `text`.
        var steps: Bool
    }

    @ObservationIgnored private let find: Find
    /// What the page searches for now, as far as it was told.
    @ObservationIgnored private var searched = ""
    @ObservationIgnored private var next: Ask?
    @ObservationIgnored private var running: Task<Void, Never>?
    /// +1 per new page: an answer about the one before says nothing.
    @ObservationIgnored private var page = 0

    public init(find: @escaping Find) { self.find = find }

    /// ⌘F: opens the bar, or gives an open one the keys. The text of the last search is found again.
    public func show() {
        fieldFocusRequests += 1
        guard !isShown else { return }
        isShown = true
        ask(Ask(text: text, back: false, steps: false))
    }

    public func setText(_ new: String) {
        guard new != text else { return }
        text = new
        if new.isEmpty { found = nil }
        ask(Ask(text: new, back: false, steps: false))
    }

    /// Return and ⌘G, ⇧Return and ⇧⌘G. Opens a closed bar.
    public func step(back: Bool) {
        guard isShown, !text.isEmpty else { return show() }
        ask(Ask(text: text, back: back, steps: true))
    }

    /// The bar goes, the highlights too; the match stays selected in the page.
    public func close() {
        guard isShown else { return }
        isShown = false
        found = nil
        pageFocusRequests += 1
        ask(Ask(text: "", back: false, steps: false))
    }

    /// The tab loads: the page forgot the search, the next step starts it over.
    public func pageChanged() {
        page += 1
        searched = ""
        found = nil
    }

    private func ask(_ ask: Ask) {
        next = ask
        guard running == nil else { return }
        running = Task { [weak self] in
            while let self, await self.runNext() {}
        }
    }

    /// False: nothing left to ask.
    private func runNext() async -> Bool {
        guard let ask = next else {
            running = nil
            return false
        }
        next = nil
        guard ask.steps || ask.text != searched else { return true }
        let asked = page
        searched = ask.text
        do {
            let answer = try await find(ask.text, ask.back)
            if asked == page, isShown, ask.text == text, !text.isEmpty { found = answer }
        } catch {
            guard asked == page else { return true }
            searched = ""
            found = nil
        }
        return true
    }

    /// Test seam: waits until nothing is asked.
    func idle() async { while let running { await running.value } }
}

/// The find bars of one window's tabs, while the tabs live.
@MainActor public final class BrowserFindModels {
    private struct Entry {
        let model: BrowserFindModel
        /// The model asks it: another one (re-paired, a new route) needs another model.
        let store: DaemonStore
    }

    private var entries: [BrowserTabID: Entry] = [:]

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }

    public func model(for tab: BrowserTabID, store: DaemonStore) -> BrowserFindModel {
        if let entry = entries[tab], entry.store === store { return entry.model }
        let model = BrowserFindModel { text, back in try await store.findInBrowser(tab, text: text, back: back) }
        entries[tab] = Entry(model: model, store: store)
        return model
    }

    /// Drops the bars of tabs that are in none of `sessions`.
    public func retain(sessions: [Session]) {
        guard !entries.isEmpty else { return }
        let live = Set(sessions.flatMap { ($0.browserTabs ?? []).map(\.id) })
        entries = entries.filter { live.contains($0.key) }
    }

    /// Another host: its ids are another daemon's.
    public func removeAll() { entries.removeAll() }
}
