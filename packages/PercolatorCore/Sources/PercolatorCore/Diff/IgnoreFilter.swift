import Foundation
import os
import Synchronization

/// Tells a watcher batch that only touches git-ignored paths (build output: `.build`, DerivedData, `node_modules`) from
/// one that can change `git status` or a diff, so a build doesn't rerun git on every write (#645).
///
/// A path is ignored when one of its folder prefixes (`a/`, `a/b/`) or the path itself is: verdicts are cached per
/// prefix, so once `.build/` is known every later write under it is dropped without git. Unknown candidates of a batch go
/// to one `check-ignore --stdin -z` (one at a time per filter; a batch waiting behind another re-reads the cache first).
/// check-ignore never reports a tracked path, nor a folder holding one (git status still reports a tracked file in an
/// ignored folder; `IgnoreFilterTests` pins this). Per path only candidates down to the first ignored one are cached.
/// Anything undecided counts (relevant): a failed or slow git, an empty batch, the root itself.
///
/// The cache starts over (generation + 1: a check already running caches nothing) on a rescan, a path outside the root
/// or under its `.git` (HEAD, index, refs: what is tracked), or a `.gitignore` / nested `.git` not under a known-ignored
/// folder; and past `maxCached` entries. An `info/exclude` or global excludes edit is not seen until then. Outside a
/// repository the filter turns itself off (everything relevant, no more git).
final class IgnoreFilter: Sendable {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "git-status")
    /// A slow check-ignore decides nothing rather than hold a batch with a real edit (as `FileService`'s 2 s).
    static let checkTimeout: Duration = .seconds(2)

    private struct State {
        /// Relative candidate (`a/` folder, `a/b.o` path) -> ignored.
        var cache: [String: Bool] = [:]
        /// +1 per clear: a check started before it caches nothing.
        var generation: UInt64 = 0
        /// Outside a repository: every batch relevant, no git.
        var off = false
        /// The newest check; the next one waits for it, so concurrent batches never ask git the same thing twice.
        var tail: Task<Void, Never>?
    }

    private let root: String
    private let git: Git
    private let maxCached: Int
    private let state = Mutex(State())

    /// `git` should be read-only and bounded like the caller's own git (the service's gate).
    init(root: URL, git: Git, maxCached: Int = 20_000) {
        self.root = root.canonicalized.path
        self.git = git
        self.maxCached = max(1, maxCached)
    }

    /// Cached verdicts (for tests).
    var cachedCount: Int { state.withLock { $0.cache.count } }

    /// Decides from the cache alone: true = relevant, false = every path ignored, nil = needs `isRelevant`. Never runs git.
    func cachedVerdict(_ events: FileEvents) -> Bool? {
        switch classify(events) {
        case .relevant: true
        case .ignored: false
        case .unknown: nil
        }
    }

    /// Whether the batch can change git's view of the workspace; asks git for what the cache doesn't know.
    func isRelevant(_ events: FileEvents) async -> Bool {
        guard case .unknown = classify(events) else { return cachedVerdict(events) ?? true }
        let check = state.withLock { state -> Task<Void, Never> in
            let previous = state.tail
            let next = Task { [self] in
                await previous?.value
                // The previous check may have answered this batch already.
                if case let .unknown(paths) = classify(events) { await resolve(paths) }
            }
            state.tail = next
            return next
        }
        await check.value
        // Still undecided (git failed, or a clear raced the check): relevant.
        return cachedVerdict(events) ?? true
    }

    private enum Classification {
        case relevant
        case ignored
        /// Relative paths the cache can't decide (all others ignored).
        case unknown([String])
    }

    private func classify(_ events: FileEvents) -> Classification {
        if state.withLock({ $0.off }) { return .relevant }
        if events.rescan {
            // Dropped events may have been a `.gitignore` or index write.
            clear()
            return .relevant
        }
        if events.paths.isEmpty { return .relevant }
        var unknown: [String] = []
        for path in events.paths {
            guard let relative = relative(path) else {
                clear()
                return .relevant
            }
            if relative.isEmpty { return .relevant }
            let components = relative.split(separator: "/")
            if components.first == ".git" {
                clear()
                return .relevant
            }
            let verdict: Bool? = state.withLock { Self.verdict(relative, $0.cache) }
            if verdict == true { continue }
            // A nested repository or ignore rules not under a known-ignored folder (`.build/checkouts/x/.git` is): may
            // change what is ignored.
            if components.contains(".git") || components.last == ".gitignore" {
                clear()
                return .relevant
            }
            if verdict == false { return .relevant }
            unknown.append(relative)
        }
        return unknown.isEmpty ? .ignored : .unknown(unknown)
    }

    private func clear() {
        state.withLock { state in
            state.cache.removeAll()
            state.generation += 1
        }
    }

    /// Relative to the root ("" = the root); nil outside it.
    private func relative(_ path: String) -> String? {
        if path == root { return "" }
        guard path.hasPrefix(root + "/") else { return nil }
        var relative = String(path.dropFirst(root.count + 1))
        while relative.hasSuffix("/") { relative.removeLast() }
        return relative
    }

    /// true = ignored (some candidate is), false = relevant (every candidate known not ignored), nil = undecided.
    private static func verdict(_ relative: String, _ cache: [String: Bool]) -> Bool? {
        var known = true
        for candidate in candidates(relative) {
            switch cache[candidate] {
            case true?: return true
            case false?: continue
            case nil: known = false
            }
        }
        return known ? false : nil
    }

    /// `a/b/c.o` -> `a/`, `a/b/`, `a/b/c.o`: folders top-down (trailing `/`, so `build/` rules match), then the path.
    static func candidates(_ relative: String) -> [String] {
        let components = relative.split(separator: "/", omittingEmptySubsequences: true)
        var result: [String] = []
        var prefix = ""
        for component in components.dropLast() {
            prefix += component + "/"
            result.append(prefix)
        }
        if let last = components.last { result.append(prefix + last) }
        return result
    }

    // MARK: Git

    private func resolve(_ paths: [String]) async {
        let (known, generation) = state.withLock { ($0.cache, $0.generation) }
        var asked: [String] = []
        var seen: Set<String> = []
        for path in paths {
            for candidate in Self.candidates(path) where known[candidate] == nil && seen.insert(candidate).inserted {
                asked.append(candidate)
            }
        }
        guard !asked.isEmpty, let reported = await checkIgnore(asked) else { return }
        // Per path, top-down until its first ignored candidate: what lies below it never needs a verdict of its own.
        var verdicts: [String: Bool] = [:]
        for path in paths {
            for candidate in Self.candidates(path) where known[candidate] == nil {
                let ignored = reported.contains(candidate)
                // A path ignored as a folder (a `build/` rule, judged by lstat) is cached as that folder, so a file of
                // the same name later is asked again.
                if ignored, !candidate.hasSuffix("/"), isDirectory(candidate) {
                    verdicts[candidate + "/"] = true
                } else {
                    verdicts[candidate] = ignored
                }
                if ignored { break }
            }
        }
        state.withLock { state in
            // Cleared while git ran: these verdicts may predate the change.
            guard state.generation == generation else { return }
            if state.cache.count + verdicts.count > maxCached { state.cache.removeAll() }
            state.cache.merge(verdicts) { _, new in new }
        }
    }

    private func isDirectory(_ relative: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root + "/" + relative, isDirectory: &directory) && directory.boolValue
    }

    /// The candidates git ignores; nil when git failed, timed out or refused (exit 128: a path in a submodule, pathspec
    /// magic): nothing cached. Outside a repository the filter turns off.
    private func checkIgnore(_ candidates: [String]) async -> Set<String>? {
        let input = candidates.map { $0 + "\0" }.joined()
        do {
            let output = try await git.run(
                DiffComputer.readOnly + ["check-ignore", "--stdin", "-z"], in: URL(fileURLWithPath: root, isDirectory: true),
                input: Data(input.utf8), timeout: Self.checkTimeout
            )
            return Set(output.split(separator: "\0").map(String.init))
        } catch let error as GitError where error.status == 1 {
            return []
        } catch let error as GitError where GitStatusService.isNotARepository(error) {
            state.withLock { $0.off = true }
            return nil
        } catch {
            Self.logger.debug("check-ignore failed in \(self.root, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
