import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// What loads a tab's page again as it was (#1666, ADR 0070): its address, the entries behind and ahead of it, and whose
/// rules it was under. `back`/`forward` are the host's own JSON (`history` event = `tab.create` args: `[url, title, …]`).
struct BrowserPageHistory: Codable, Hashable, Sendable {
    static let none = "[]"
    /// The host's limits (`page_history.h` `kMaxHistoryEntries|Json|Url`): it refuses a whole list past one.
    static let maxEntries = 50
    static let maxJSON = 30000
    static let maxURL = 8192

    var url: String
    var back = Self.none
    var forward = Self.none
    var origin: BrowserNavigationOrigin = .person

    var hasBack: Bool { Self.entries(back).count > 1 }
    var hasForward: Bool { Self.entries(forward).count > 1 }
    /// Nothing the tab's own record doesn't say.
    var isPlain: Bool { !hasBack && !hasForward && origin == .person }

    /// The history for loading `target`: this one for the same page, else a new page after it (Forward is dropped, as after
    /// any new link). `title`: this page's.
    func moving(to target: String, title: String?) -> BrowserPageHistory {
        guard target != url else { return self }
        guard Self.isSaveable(url) else { return BrowserPageHistory(url: target, back: back, origin: origin) }
        return BrowserPageHistory(url: target, back: Self.json(Self.entries(back) + [url, title ?? ""]), origin: origin)
    }

    /// As the host's `Saveable`: a page that can load again.
    private static func isSaveable(_ url: String) -> Bool {
        let scheme = url.prefix { $0 != ":" }.lowercased()
        return url.utf8.count <= maxURL && (scheme == "http" || scheme == "https" || url.hasPrefix("file:///"))
    }

    /// `entries` within the host's limits: the oldest go first.
    private static func json(_ entries: [String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        var kept = Array(entries.suffix(maxEntries * 2))
        while !kept.isEmpty, let data = try? encoder.encode(kept) {
            if data.count <= maxJSON { return String(decoding: data, as: UTF8.self) }
            kept.removeFirst(2)
        }
        return none
    }

    private static func entries(_ json: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }
}

/// `BrowserPageHistory` per tab in the daemon's database. Writes run in order on a queue of its own.
struct BrowserHistoryStore: Sendable {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "browser-history")
    /// Far over what the host sends (`kMaxHistoryJson` each way).
    static let maxReadBytes = 256 * 1024

    let database: DaemonDatabase?
    private let queue = DispatchQueue(label: "dev.percolator.browser-history", qos: .utility)

    init(database: DaemonDatabase?) { self.database = database }

    struct Entry: Hashable, Sendable {
        var session: SessionID
        var page: BrowserPageHistory
    }

    /// An unreadable row is skipped and stays until its tab writes a new one.
    func load() -> [BrowserTabID: Entry] {
        guard let database else { return [:] }
        do {
            var entries: [BrowserTabID: Entry] = [:]
            for row in try database.read({ try $0.browserHistories() }) {
                guard let id = BrowserTabID(string: row.tabID), let session = SessionID(string: row.sessionID),
                      row.json.count <= Self.maxReadBytes,
                      let page = try? PercolatorJSON.decoder().decode(BrowserPageHistory.self, from: row.json) else {
                    Self.logger.error("Skipped the unreadable history of browser tab \(row.tabID, privacy: .public)")
                    continue
                }
                entries[id] = Entry(session: session, page: page)
            }
            return entries
        } catch {
            Self.logger.error("Couldn't read the browser tabs' history: \(String(describing: error), privacy: .public)")
            return [:]
        }
    }

    func save(_ entry: Entry, of id: BrowserTabID) {
        write(id) { tx in
            if entry.page.isPlain { return try tx.deleteBrowserHistory(tabID: id.description) }
            let json = try PercolatorJSON.encoder().encode(entry.page)
            try tx.upsertBrowserHistory(tabID: id.description, sessionID: entry.session.description, json: json)
        }
    }

    func remove(_ id: BrowserTabID) {
        write(id) { try $0.deleteBrowserHistory(tabID: id.description) }
    }

    /// Every write so far is on disk.
    func flush() async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    private func write(_ id: BrowserTabID, _ body: @escaping @Sendable (DaemonTransaction) throws -> Void) {
        guard let database else { return }
        queue.async {
            do { try database.write { try body($0) } } catch {
                Self.logger.error("Couldn't save the history of browser tab \(id.description, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
    }
}
