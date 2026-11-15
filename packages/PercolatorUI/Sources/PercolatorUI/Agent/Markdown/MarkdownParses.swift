import Foundation
import Observation
import SwiftUI

/// Finished agent text parsed off the main thread on request (#629): a view or the transcript table that finds a text
/// unparsed asks here, never parses itself. One parse per text in flight; `then` runs on main once the blocks are in
/// `cache`. `landed` moves on every landing, so a view waiting on a parse (`PendingMarkdown`) redraws.
@MainActor @Observable final class MarkdownParses {
    static let shared = MarkdownParses(cache: .shared)

    @ObservationIgnored let cache: MarkdownBlockCache
    /// Bumped when a requested parse, a `parseNow` or a prewarm batch lands.
    private(set) var landed = 0

    private struct Held {
        let text: String
        let linkingFiles: Bool
        let priority: TaskPriority
        let key: MarkdownBlockCache.Key
    }

    @ObservationIgnored private var waiting: [MarkdownBlockCache.Key: [@MainActor () -> Void]] = [:]
    @ObservationIgnored private var held: [Held] = []

    init(cache: MarkdownBlockCache) { self.cache = cache }

    /// Texts parsing (or held) now.
    var inFlight: Int { waiting.count }

    /// Parses `text` off the main thread at `priority` unless cached; `then` runs on main once it is (at once if it
    /// already is). A text already parsing adds `then` to that parse.
    func request(_ text: String, linkingFiles: Bool, priority: TaskPriority = .userInitiated,
                 then: (@MainActor () -> Void)? = nil) {
        let key = MarkdownBlockCache.Key(text, linkingFiles: linkingFiles)
        if cache.cached(text, key: key) != nil {
            then?()
            return
        }
        if waiting[key] != nil {
            if let then { waiting[key]?.append(then) }
            return
        }
        waiting[key] = then.map { [$0] } ?? []
        let parse = Held(text: text, linkingFiles: linkingFiles, priority: priority, key: key)
        if holdsParses { held.append(parse) } else { start(parse) }
    }

    /// `text`'s blocks parsed here on the main thread: only for the rows a transcript shows on its first fill, which
    /// must never draw before their text renders.
    func parseNow(_ text: String, linkingFiles: Bool) -> [AgentMarkdownBlock] {
        if let blocks = cache.cached(text, linkingFiles: linkingFiles) { return blocks }
        let blocks = cache.parse(text, linkingFiles: linkingFiles)
        landed += 1
        return blocks
    }

    /// Parses `texts` in order at `.utility` (`MarkdownPrewarm.prepare`: blocks and code highlights), then lands once:
    /// views waiting on any of them look again.
    func prewarm(_ texts: [String], linkingFiles: Bool) {
        guard !texts.isEmpty else { return }
        if holdsParses {
            heldBatches.append((texts, linkingFiles))
            return
        }
        let cache = cache
        Task.detached(priority: .utility) { [weak self] in
            for text in texts { MarkdownPrewarm.prepare(text, linkingFiles: linkingFiles, blocks: cache) }
            await self?.batchLanded()
        }
    }

    private func batchLanded() { landed += 1 }

    private func start(_ parse: Held) {
        let cache = cache
        Task.detached(priority: parse.priority) { [weak self] in
            // A prewarm batch may have got there first.
            if cache.cached(parse.text, key: parse.key) == nil { _ = cache.parse(parse.text, linkingFiles: parse.linkingFiles) }
            await self?.finished(parse.key)
        }
    }

    private func finished(_ key: MarkdownBlockCache.Key) {
        landed += 1
        for then in waiting.removeValue(forKey: key) ?? [] { then() }
    }

    // MARK: Test hooks

    /// Requests and prewarm batches wait instead of starting until this is cleared (a test looks at what shows before
    /// a parse lands).
    @ObservationIgnored var holdsParses = false {
        didSet {
            guard !holdsParses else { return }
            let parses = held, batches = heldBatches
            held.removeAll()
            heldBatches.removeAll()
            parses.forEach(start)
            for batch in batches { prewarm(batch.texts, linkingFiles: batch.linkingFiles) }
        }
    }
    @ObservationIgnored private var heldBatches: [(texts: [String], linkingFiles: Bool)] = []
}

extension EnvironmentValues {
    /// The parses finished Markdown asks for (nil: `MarkdownParses.shared`); the transcript table passes its own.
    @Entry var markdownParses: MarkdownParses?
    /// A finished text not parsed yet parses at once, on main: only a host whose rows nothing measures ahead (the iOS
    /// placeholder stack), where a skeleton would be swapped in view.
    @Entry var markdownParsesOnMiss = false
}
