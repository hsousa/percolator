import Foundation
import os
import PercolatorProtocol

/// ADR 0054: once, at startup before any agent runs, moves the Codex rollouts and Claude transcripts of every conversation
/// the daemon knows out of the person's real `~/.codex` / `~/.claude` into the home of the account that runs it. Never
/// overwrites (an existing target keeps its source where it is); a failure leaves no marker, so the next start retries.
enum ConversationHomeMove {
    /// One conversation and the home it belongs in: `CODEX_HOME` for Codex, `CLAUDE_CONFIG_DIR` for Claude.
    struct Item: Sendable, Hashable {
        var conversationID: String
        var provider: ProviderID
        var home: URL
    }

    struct Outcome: Sendable, Equatable {
        var moved = 0
        var skipped = 0
        var failed = 0
    }

    /// In the accounts root (a hidden name, so never read as a provider folder): written once every move succeeded.
    static let markerName = ".conversations-moved-0054"

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "accounts")

    /// `runOnce` unless `marker`'s directory already holds the marker: the items of `sessions`, moved off the pool, then
    /// the marker when nothing failed.
    static func runOnce(sessions: [Session], accounts: AccountStore, realCodex: URL, realClaude: URL, marker: URL) async {
        let file = marker.appending(path: markerName)
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        let plan = await items(for: sessions, accounts: accounts)
        var outcome = await BlockingIO.runToCompletion { run(plan.items, realCodex: realCodex, realClaude: realClaude) }
        outcome.failed += plan.unprepared
        logger.info("""
            Conversation move: \(outcome.moved) moved, \(outcome.skipped) already there, \(outcome.failed) failed
            """)
        guard outcome.failed == 0 else { return }
        do {
            try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data().write(to: file)
        } catch {
            logger.error("Couldn't record the conversation move: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Every conversation (current and earlier) of every agent, with its account's home: a System Codex agent's in the
    /// System Codex home, a Claude agent's in its account's config directory (System's or a stored one's). A stored
    /// Codex account's rollouts were always private; a pin to an account the store no longer has moves nothing. An agent
    /// whose home can't be laid out counts in `unprepared` (a failure: the next start retries).
    static func items(for sessions: [Session], accounts: AccountStore) async -> (items: [Item], unprepared: Int) {
        var items: Set<Item> = []
        var unprepared = 0
        for session in sessions {
            for agent in session.ownedAgents {
                let provider = agent.provider ?? .claude
                let ids = agent.previousConversationIDs + [agent.conversationID].compactMap(\.self)
                guard !ids.isEmpty else { continue }
                let home: URL?
                do { home = try await self.home(for: agent.accountID, provider: provider, accounts: accounts) } catch {
                    logger.error("Conversation move: no home for \(provider.rawValue, privacy: .public): \(((error as? ProtocolError)?.message ?? error.localizedDescription), privacy: .public)")
                    unprepared += 1
                    continue
                }
                guard let home else { continue }
                for id in ids { items.insert(Item(conversationID: id, provider: provider, home: home)) }
            }
        }
        return (Array(items), unprepared)
    }

    /// nil: nothing of this agent's to move (another provider, a stored Codex account, an account that is gone).
    private static func home(for pin: AccountID?, provider: ProviderID, accounts: AccountStore) async throws -> URL? {
        let system = pin.map(Account.isSystem) ?? true
        switch provider {
        case .codex:
            guard system else { return nil }
            return try await accounts.ensureSystemHome(.codex)
        case .claude:
            if system { return try await accounts.ensureSystemHome(.claude) }
            guard let pin, await accounts.account(pin)?.provider == ProviderID.claude.rawValue else { return nil }
            return try await accounts.ensureConfigDir(pin)
        default:
            return nil
        }
    }

    /// Moves each item's files from the real homes into its home. Ids that aren't a plain file name are ignored.
    static func run(_ items: [Item], realCodex: URL, realClaude: URL) -> Outcome {
        var outcome = Outcome()
        let items = items.filter { PercolatorPaths.isSafeFileName($0.conversationID) }
        let codex = Dictionary(items.filter { $0.provider == .codex }.map { ($0.conversationID, $0.home) }) { first, _ in first }
        if !codex.isEmpty {
            for (source, relative) in rollouts(in: realCodex) {
                guard let id = rolloutID(source.lastPathComponent), let home = codex[id] else { continue }
                move(source, to: home.appending(path: relative), &outcome)
            }
        }
        let claude = items.filter { $0.provider == .claude }
        let projects = realClaude.appending(path: "projects", directoryHint: .isDirectory)
        var folders: [String] = []
        if !claude.isEmpty, exists(projects) {
            do { folders = try FileManager.default.contentsOfDirectory(atPath: projects.path) } catch {
                logger.error("Conversation move: can't list Claude projects: \(error.localizedDescription, privacy: .public)")
                outcome.failed += 1
            }
        }
        for item in claude {
            // A listed entry is one path component; Claude's folder names (the whole workspace path) can be long.
            for folder in folders where !folder.isEmpty && folder != "." && folder != ".." && !folder.contains("/") {
                for name in ["\(item.conversationID).jsonl", item.conversationID] {
                    let source = projects.appending(path: folder).appending(path: name)
                    guard exists(source) else { continue }
                    move(source, to: item.home.appending(path: "projects").appending(path: folder).appending(path: name), &outcome)
                }
            }
            let history = realClaude.appending(path: "file-history").appending(path: item.conversationID)
            if exists(history) {
                move(history, to: item.home.appending(path: "file-history").appending(path: item.conversationID), &outcome)
            }
        }
        return outcome
    }

    /// `rollout-*.jsonl` (or `.jsonl.zst`) files under the real Codex home's `sessions/` and `archived_sessions/`, with their path relative
    /// to it. Links are never followed.
    private static func rollouts(in codexHome: URL) -> [(URL, String)] {
        var found: [(URL, String)] = []
        for folder in ["sessions", "archived_sessions"] {
            let root = codexHome.appending(path: folder, directoryHint: .isDirectory)
            guard let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
            ) else { continue }
            let prefix = root.standardizedFileURL.path + "/"
            for case let url as URL in walker {
                let name = url.lastPathComponent
                guard name.hasPrefix("rollout-"), rolloutExtensions.contains(where: name.hasSuffix),
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(prefix) else { continue }
                found.append((url, folder + "/" + path.dropFirst(prefix.count)))
            }
        }
        return found
    }

    /// A rollout is plain or, in newer Codex versions, zstd-compressed.
    private static let rolloutExtensions = [".jsonl", ".jsonl.zst"]

    /// The thread id a rollout file ends with (`rollout-<timestamp>-<uuid>.jsonl[.zst]`).
    private static func rolloutID(_ name: String) -> String? {
        guard let ext = rolloutExtensions.last(where: name.hasSuffix) else { return nil }
        let stem = name.dropLast(ext.count)
        guard stem.count > 36 else { return nil }
        return String(stem.suffix(36))
    }

    private static func move(_ source: URL, to target: URL, _ outcome: inout Outcome) {
        let fm = FileManager.default
        guard !exists(target) else {
            outcome.skipped += 1
            return
        }
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.moveItem(at: source, to: target)
            outcome.moved += 1
        } catch {
            outcome.failed += 1
            logger.error("Couldn't move \(source.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// True for anything at the path, a dangling link included.
    private static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }
}
