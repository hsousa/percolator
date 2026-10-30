import Foundation
import os
import PercolatorProtocol

/// What Claude reports beyond one agent, kept per host in `<home>/claude-cache.json`: each account's usage windows and plan,
/// the model catalog and the slash command names. It is a cache: losing it costs nothing but the numbers until the next
/// turn. The store owns the data and the file; `StateStore` mirrors it for snapshots and is the only publisher of its
/// events.
actor HostCacheStore: HostCaching {
    static let fileVersion = 1
    /// A catalog or usage map larger than this is truncated on load and on record (the file is hand-editable).
    static let maxModels = 512
    static let maxAccounts = 256

    private struct File: Codable {
        var version: Int
        var usage: [AccountID: AccountUsage]
        var modelCatalog: [ClaudeModel]
        var contextWindows: [String: Int]?
        var slashCommands: [String]?

        init(version: Int, usage: [AccountID: AccountUsage], modelCatalog: [ClaudeModel], contextWindows: [String: Int]?, slashCommands: [String]?) {
            self.version = version
            self.usage = usage
            self.modelCatalog = modelCatalog
            self.contextWindows = contextWindows
            self.slashCommands = slashCommands
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            usage = try container.decode([AccountID: AccountUsage].self, forKey: .usage)
            modelCatalog = try container.decode([ClaudeModel].self, forKey: .modelCatalog)
            // Lenient: a wrong-typed map costs the windows, not the usage and catalog.
            contextWindows = (try? container.decodeIfPresent([String: Int].self, forKey: .contextWindows)) ?? nil
            slashCommands = (try? container.decodeIfPresent([String].self, forKey: .slashCommands)) ?? nil
        }
    }

    private struct VersionProbe: Decodable {
        var version: Int
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "host-cache")

    private let url: URL
    private let state: StateStore
    private var usage: [AccountID: AccountUsage] = [:]
    private var catalog: [ClaudeModel] = []
    private var slashCommands: [String] = []
    /// Each model's context window, by the model name Claude reported it under (daemon-only, not on the wire).
    private var contextWindows: [String: Int] = [:]
    static let maxContextWindowModels = 64
    static let maxContextModelKeyBytes = 128
    static let maxContextWindow = 100_000_000
    /// A file written by a newer percolatord: never overwritten, so the cache stays in memory only.
    private var persists = true
    /// The file on disk is unreadable and still in place; the first write moves it aside rather than lose it.
    private var corruptOnDisk = false

    /// Whether an account still exists; usage for any other is ignored (a removed account's running agent can still report).
    typealias AccountCheck = @Sendable (AccountID) async -> Bool
    private let isKnownAccount: AccountCheck
    /// A report whose windows equal the stored ones and is newer than this changes nothing.
    static let refreshInterval: TimeInterval = 60

    init(url: URL, state: StateStore, isKnownAccount: @escaping AccountCheck = { _ in true }) {
        self.url = url
        self.state = state
        self.isKnownAccount = isKnownAccount
    }

    /// Utilization is a fraction: clamped to 0...1, and a window that isn't a finite number is dropped.
    private static func sanitized(_ window: UsageWindow?) -> UsageWindow? {
        guard var window, window.utilization.isFinite else { return nil }
        window.utilization = min(1, max(0, window.utilization))
        return window
    }

    private static func sanitized(_ usage: AccountUsage) -> AccountUsage {
        var usage = usage
        usage.fiveHour = sanitized(usage.fiveHour)
        usage.sevenDay = sanitized(usage.sevenDay)
        usage.plan = usage.plan.flatMap(AccountUsage.sanitizedPlan)
        return usage
    }

    /// Byte caps on catalog strings (the file is hand-editable, and Claude's answer is untrusted).
    static let maxValueBytes = AgentSettings.maxModelLength
    static let maxDisplayNameBytes = 128
    static let maxDescriptionBytes = 256
    static let maxEffortLevelBytes = 16

    /// A model whose value is over `maxValueBytes` is dropped (so is an over-long resolved model, an effort level over
    /// `maxEffortLevelBytes`); its display name and description are cut at a character boundary.
    static func sanitized(_ models: [ClaudeModel]) -> [ClaudeModel] {
        let kept = models.compactMap { model -> ClaudeModel? in
            guard model.value.utf8.count <= maxValueBytes else { return nil }
            var model = model
            if let resolved = model.resolvedModel, resolved.utf8.count > maxValueBytes { model.resolvedModel = nil }
            model.displayName = truncated(model.displayName, toBytes: maxDisplayNameBytes)
            model.description = model.description.map { truncated($0, toBytes: maxDescriptionBytes) }
            model.effortLevels = model.effortLevels?.filter { $0.utf8.count <= maxEffortLevelBytes }
            return model
        }
        return Array(kept.prefix(maxModels))
    }

    private static func validWindow(_ window: Int, model: String) -> Bool {
        !model.isEmpty && model.utf8.count <= maxContextModelKeyBytes && (1...maxContextWindow).contains(window)
    }

    /// Entries with an over-long key or a window outside 1...100_000_000 are dropped, and the map is cut to 64 models.
    static func sanitized(windows: [String: Int]) -> [String: Int] {
        let kept = windows.filter { validWindow($0.value, model: $0.key) }.sorted { $0.key < $1.key }.prefix(maxContextWindowModels)
        return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    /// The longest prefix of whole characters within `limit` UTF-8 bytes.
    static func truncated(_ text: String, toBytes limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var result = ""
        var bytes = 0
        for character in text {
            bytes += character.utf8.count
            guard bytes <= limit else { break }
            result.append(character)
        }
        return result
    }

    /// Reads the file into memory and the state store's snapshot (no events: nobody is listening yet). A missing file is
    /// empty; a corrupt one starts empty and is left in place, a newer one is ignored and never overwritten.
    @discardableResult
    func load() async -> [StateIssue] {
        var issues: [StateIssue] = []
        if let data = try? Data(contentsOf: url) {
            let decoder = PercolatorJSON.decoder()
            if let probe = try? decoder.decode(VersionProbe.self, from: data), probe.version > Self.fileVersion {
                persists = false
                issues.append(StateIssue(file: url.path, message: "Written by a newer percolatord (schema \(probe.version)); ignored and kept in memory only"))
            } else if let file = try? decoder.decode(File.self, from: data) {
                usage = Dictionary(uniqueKeysWithValues: file.usage.sorted { $0.key < $1.key }.prefix(Self.maxAccounts).map { ($0.key, Self.sanitized($0.value)) })
                catalog = Self.sanitized(file.modelCatalog)
                contextWindows = Self.sanitized(windows: file.contextWindows ?? [:])
                slashCommands = SlashCommandList.sanitized(file.slashCommands ?? [])
            } else {
                corruptOnDisk = true
                issues.append(StateIssue(file: url.path, message: "Unreadable; starting empty and leaving the file in place"))
            }
        }
        for issue in issues {
            Self.logger.warning("\(issue.file, privacy: .public): \(issue.message, privacy: .public)")
        }
        await state.restoreHostCache(usage: usage, modelCatalog: catalog, slashCommands: slashCommands)
        return issues
    }

    func recordUsage(_ fiveHour: UsageWindow?, _ sevenDay: UsageWindow?, account: AccountID, at date: Date) async {
        let fiveHour = Self.sanitized(fiveHour), sevenDay = Self.sanitized(sevenDay)
        guard fiveHour != nil || sevenDay != nil else { return }
        if account != Account.defaultID, !(await isKnownAccount(account)) { return }
        var entry = usage[account] ?? AccountUsage(updatedAt: date)
        if let fiveHour { entry.fiveHour = fiveHour }
        if let sevenDay { entry.sevenDay = sevenDay }
        entry.updatedAt = date
        if let old = usage[account], old.fiveHour == entry.fiveHour, old.sevenDay == entry.sevenDay,
           date.timeIntervalSince(old.updatedAt) < Self.refreshInterval { return }
        guard usage[account] != nil || usage.count < Self.maxAccounts else { return }
        usage[account] = entry
        persist()
        await state.setUsage(account: account, entry)
    }

    /// Records the plan Claude reported for `account` (same rules as usage: an unknown account other than default is
    /// ignored, the account cap applies, an equal plan changes nothing). An entry with no window yet takes `date` as its
    /// `updatedAt`; one with windows keeps the time its usage was recorded.
    /// Nil (or nothing usable after `AccountUsage.sanitizedPlan`) means Claude answered without a plan: a stored one is
    /// cleared, and an entry left with neither windows nor plan goes.
    func recordPlan(_ plan: String?, account: AccountID, at date: Date) async {
        let plan = plan.flatMap(AccountUsage.sanitizedPlan)
        if account != Account.defaultID, !(await isKnownAccount(account)) { return }
        if usage[account]?.plan == plan { return }
        guard let plan else {
            guard var entry = usage[account] else { return }
            entry.plan = nil
            if entry.fiveHour == nil, entry.sevenDay == nil {
                usage[account] = nil
                persist()
                await state.removeUsage(account: account)
            } else {
                usage[account] = entry
                persist()
                await state.setUsage(account: account, entry)
            }
            return
        }
        guard usage[account] != nil || usage.count < Self.maxAccounts else { return }
        var entry = usage[account] ?? AccountUsage(updatedAt: date)
        entry.plan = plan
        if entry.fiveHour == nil, entry.sevenDay == nil { entry.updatedAt = date }
        usage[account] = entry
        persist()
        await state.setUsage(account: account, entry)
    }

    /// Drops an account's usage (the account was removed).
    func removeUsage(account: AccountID) async {
        if usage.removeValue(forKey: account) != nil { persist() }
        await state.removeUsage(account: account)
    }

    func hasCatalog() -> Bool {
        !catalog.isEmpty
    }

    func recordCatalog(_ models: [ClaudeModel]) async {
        let capped = Self.sanitized(models)
        guard !capped.isEmpty, capped != catalog else { return }
        catalog = capped
        persist()
        await state.setModelCatalog(capped)
    }

    /// Whether a slash command list is stored (a stored account's probe records one only then).
    func hasSlashCommands() -> Bool {
        !slashCommands.isEmpty
    }

    /// The host's slash commands (a probe's `initialize` answer, run in the daemon home): sanitized; an empty or equal
    /// list changes nothing.
    func recordSlashCommands(_ names: [String]) async {
        let names = SlashCommandList.sanitized(names)
        guard !names.isEmpty, names != slashCommands else { return }
        slashCommands = names
        persist()
        await state.setSlashCommands(names)
    }

    func recordContextWindow(_ window: Int, model: String) {
        guard Self.validWindow(window, model: model), contextWindows[model] != window else { return }
        guard contextWindows[model] != nil || contextWindows.count < Self.maxContextWindowModels else { return }
        contextWindows[model] = window
        persist()
    }

    /// An exact entry only: `X[1m]` and `X` are different windows.
    func contextWindow(for model: String) -> Int? {
        contextWindows[model]
    }

    private func persist() {
        guard persists else { return }
        do {
            if corruptOnDisk {
                let stamp = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8).lowercased())"
                let aside = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent).corrupt-\(stamp)")
                try FileManager.default.moveItem(at: url, to: aside)
                corruptOnDisk = false
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let file = File(
                version: Self.fileVersion, usage: usage, modelCatalog: catalog, contextWindows: contextWindows, slashCommands: slashCommands
            )
            try PercolatorJSON.encoder().encode(file).write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Couldn't write \(self.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
