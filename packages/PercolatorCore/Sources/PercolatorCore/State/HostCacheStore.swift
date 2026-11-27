import Foundation
import os
import PercolatorProtocol

/// What the agent providers report beyond one agent, kept per host in `<home>/claude-cache.json` (the name predates
/// providers): each account's usage windows and plan, and per provider the model catalog and the slash command names.
/// It is a cache: losing it costs nothing but the numbers until the next turn. The store owns the data and the file;
/// `StateStore` mirrors it for snapshots and is the only publisher of its events.
///
/// The file keys catalogs and commands by provider (`modelCatalogs`, `providerSlashCommands`); a file from before
/// providers (`modelCatalog`, `slashCommands`) loads as Claude's, and the next write uses the new keys only.
actor HostCacheStore: HostCaching {
    static let fileVersion = 1
    /// A catalog or usage map larger than this is truncated on load and on record (the file is hand-editable).
    static let maxModels = 512
    static let maxAccounts = 256
    /// Providers with a catalog (or a slash command list) kept; a further one is dropped on load and refused on record.
    static let maxProviders = 16
    /// A provider key longer than this (or empty) is dropped on load.
    static let maxProviderKeyBytes = 64

    /// Decodes a `T`, or nil when the value isn't one (so one bad entry of a map costs only itself).
    private struct Lenient<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
    }

    private struct File: Codable {
        var version: Int
        var usage: [AccountID: AccountUsage]
        /// Per provider, by its raw id (unknown providers' entries are kept as they are).
        var modelCatalogs: [String: [ModelInfo]]
        var slashCommands: [String: [String]]
        var contextWindows: [String: Int]?
        /// Per provider, each slash command's decayed run count (#824); entries checked on load (`sanitized(usage:)`).
        var slashCommandUsage: [String: [String: SlashCommandUse]] = [:]
        /// What the lenient decode dropped (a provider entry that isn't a list of the right type), for the load's issues.
        /// Never written.
        var dropped: [String] = []

        private enum CodingKeys: String, CodingKey {
            case version, usage, modelCatalogs, providerSlashCommands, contextWindows, slashCommandUsage
            /// Before providers: Claude's catalog and commands. Read, never written.
            case modelCatalog, slashCommands
        }

        init(
            version: Int, usage: [AccountID: AccountUsage], modelCatalogs: [String: [ModelInfo]], slashCommands: [String: [String]],
            contextWindows: [String: Int]?, slashCommandUsage: [String: [String: SlashCommandUse]]
        ) {
            self.version = version
            self.usage = usage
            self.modelCatalogs = modelCatalogs
            self.slashCommands = slashCommands
            self.contextWindows = contextWindows
            self.slashCommandUsage = slashCommandUsage
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            usage = try container.decode([AccountID: AccountUsage].self, forKey: .usage)
            // Lenient from here on: a wrong-typed map (or one provider's wrong-typed entry) costs only itself.
            var dropped: [String] = []
            modelCatalogs = Self.lenientMap(container, .modelCatalogs, legacy: .modelCatalog, dropped: &dropped)
            slashCommands = Self.lenientMap(container, .providerSlashCommands, legacy: .slashCommands, dropped: &dropped)
            contextWindows = (try? container.decodeIfPresent([String: Int].self, forKey: .contextWindows)) ?? nil
            slashCommandUsage = Self.lenientUsage(container, dropped: &dropped)
            self.dropped = dropped
        }

        /// The per-provider map at `key`, entries that aren't a `[T]` dropped (each named in `dropped`); Claude's from the
        /// `legacy` key when the map has none.
        private static func lenientMap<T: Decodable>(
            _ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys, legacy: CodingKeys, dropped: inout [String]
        ) -> [String: [T]] {
            let entries = (try? container.decodeIfPresent([String: Lenient<[T]>].self, forKey: key)) ?? nil
            if entries == nil, container.contains(key), (try? container.decodeNil(forKey: key)) != true {
                dropped.append("\(key.stringValue): dropped the whole map (not an object of lists)")
            }
            for provider in (entries ?? [:]).filter({ $0.value.value == nil }).keys.sorted() {
                dropped.append("\(key.stringValue): dropped provider \"\(provider)\" (not a list of the right type)")
            }
            var map = (entries ?? [:]).compactMapValues(\.value)
            if map[ProviderID.claude.rawValue] == nil, let old = (try? container.decodeIfPresent([T].self, forKey: legacy)) ?? nil {
                map[ProviderID.claude.rawValue] = old
            }
            return map
        }

        /// `slashCommandUsage`, a wrong-typed map, provider entry or command entry dropped (each named in `dropped`).
        private static func lenientUsage(_ container: KeyedDecodingContainer<CodingKeys>, dropped: inout [String]) -> [String: [String: SlashCommandUse]] {
            let key = CodingKeys.slashCommandUsage
            guard container.contains(key), (try? container.decodeNil(forKey: key)) != true else { return [:] }
            guard let providers = try? container.decode([String: Lenient<[String: Lenient<SlashCommandUse>]>].self, forKey: key) else {
                dropped.append("\(key.stringValue): dropped the whole map (not an object of objects)")
                return [:]
            }
            var result: [String: [String: SlashCommandUse]] = [:]
            for (provider, entries) in providers.sorted(by: { $0.key < $1.key }) {
                guard let entries = entries.value else {
                    dropped.append("\(key.stringValue): dropped provider \"\(provider)\" (not an object of uses)")
                    continue
                }
                let bad = entries.filter { $0.value.value == nil }.count
                if bad > 0 { dropped.append("\(key.stringValue): dropped \(bad) unreadable use(s) of provider \"\(provider)\"") }
                result[provider] = entries.compactMapValues(\.value)
            }
            return result
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(version, forKey: .version)
            try container.encode(usage, forKey: .usage)
            try container.encode(modelCatalogs, forKey: .modelCatalogs)
            try container.encode(slashCommands, forKey: .providerSlashCommands)
            try container.encodeIfPresent(contextWindows, forKey: .contextWindows)
            if !slashCommandUsage.isEmpty { try container.encode(slashCommandUsage, forKey: .slashCommandUsage) }
        }
    }

    private struct VersionProbe: Decodable {
        var version: Int
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "host-cache")

    /// The cache's executor (#649): every record writes the file synchronously (`persist`), so the actor runs on a queue
    /// of its own, never a cooperative-pool thread (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.host-cache"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let url: URL
    private let state: StateStore
    private var usage: [AccountID: AccountUsage] = [:]
    private var catalogs: [ProviderID: [ModelInfo]] = [:]
    private var slashCommands: [ProviderID: [String]] = [:]
    /// Each provider's slash command usage (#824): at most `SlashCommandList.maxCount` names per provider, `maxProviders`.
    private var slashCommandUsage: [ProviderID: [String: SlashCommandUse]] = [:]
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
    /// A System id (`default`, `default:<provider>`) is never a stored account and is always allowed.
    typealias AccountCheck = @Sendable (AccountID) async -> Bool
    private let isKnownAccount: AccountCheck
    /// A report whose windows equal the stored ones and is newer than this changes nothing.
    static let refreshInterval: TimeInterval = 60

    init(url: URL, state: StateStore, isKnownAccount: @escaping AccountCheck = { _ in true }) {
        self.url = url
        self.state = state
        self.isKnownAccount = isKnownAccount
    }

    /// The longest window length kept (a year, in minutes); a longer or non-positive one is dropped.
    static let maxDurationMinutes = 527_040

    /// Utilization is a fraction: clamped to 0...1, and a window that isn't a finite number is dropped. A duration outside
    /// 1...`maxDurationMinutes` is dropped (the window stays).
    private static func sanitized(_ window: UsageWindow?) -> UsageWindow? {
        guard var window, window.utilization.isFinite else { return nil }
        window.utilization = min(1, max(0, window.utilization))
        if let minutes = window.durationMinutes, !(1...maxDurationMinutes).contains(minutes) { window.durationMinutes = nil }
        return window
    }

    private static func sanitized(_ usage: AccountUsage) -> AccountUsage {
        var usage = usage
        usage.fiveHour = sanitized(usage.fiveHour)
        usage.sevenDay = sanitized(usage.sevenDay)
        usage.plan = usage.plan.flatMap(AccountUsage.sanitizedPlan)
        usage.modelWeekly = usage.modelWeekly.map(sanitized(models:))
        return usage
    }

    /// Per-model windows: each window sanitized (non-finite dropped), names through `AccountUsage.sanitizedModelName`
    /// (unusable dropped), duplicate names keep the first, at most `AccountUsage.maxModelWindows`.
    private static func sanitized(models: [ModelUsageWindow]) -> [ModelUsageWindow] {
        var seen = Set<String>()
        var kept: [ModelUsageWindow] = []
        for model in models {
            guard kept.count < AccountUsage.maxModelWindows,
                  let name = AccountUsage.sanitizedModelName(model.name),
                  let window = sanitized(model.window),
                  seen.insert(name).inserted else { continue }
            kept.append(ModelUsageWindow(name: name, window: window))
        }
        return kept
    }

    /// Byte caps on catalog strings (the file is hand-editable, and Claude's answer is untrusted).
    static let maxValueBytes = AgentSettings.maxModelLength
    static let maxDisplayNameBytes = 128
    static let maxDescriptionBytes = 256
    static let maxEffortLevelBytes = 16

    /// A model whose value is over `maxValueBytes` is dropped (so is an over-long resolved model, an effort level over
    /// `maxEffortLevelBytes`); its display name and description are cut at a character boundary.
    static func sanitized(_ models: [ModelInfo]) -> [ModelInfo] {
        let kept = models.compactMap { model -> ModelInfo? in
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

    /// A file's per-provider map, each list sanitized: keys that are empty or over `maxProviderKeyBytes` and lists left
    /// empty are dropped, then at most `maxProviders` kept (Claude first, then by id).
    /// The providers dropped for being beyond the cap are named in `dropped`.
    static func sanitized<T>(
        providers map: [String: [T]], name: String, dropped: inout [String], _ sanitize: ([T]) -> [T]
    ) -> [ProviderID: [T]] {
        var lists: [ProviderID: [T]] = [:]
        for (key, list) in map.sorted(by: { $0.key < $1.key }) {
            guard !key.isEmpty, key.utf8.count <= maxProviderKeyBytes else {
                let shown = key.isEmpty ? "(empty)" : "\(key.prefix(16))…"
                dropped.append("\(name): dropped provider \"\(shown)\" (empty or over-long provider id)")
                continue
            }
            let kept = sanitize(list)
            if kept.isEmpty {
                if !list.isEmpty { dropped.append("\(name): dropped provider \"\(key)\" (nothing usable in its list)") }
            } else {
                lists[ProviderID(key)] = kept
            }
        }
        let capped = lists.cappedClaudeFirst(maxProviders)
        let over = lists.keys.filter { capped[$0] == nil }.sorted()
        if !over.isEmpty {
            dropped.append("\(name): dropped \(over.count) provider(s) beyond the cap of \(maxProviders): \(over.map(\.rawValue).joined(separator: ", "))")
        }
        return capped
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
                var dropped = file.dropped
                catalogs = Self.sanitized(providers: file.modelCatalogs, name: "modelCatalogs", dropped: &dropped) { Self.sanitized($0) }
                contextWindows = Self.sanitized(windows: file.contextWindows ?? [:])
                slashCommands = Self.sanitized(providers: file.slashCommands, name: "providerSlashCommands", dropped: &dropped) {
                    SlashCommandList.sanitized($0)
                }
                slashCommandUsage = Self.sanitized(usage: file.slashCommandUsage, dropped: &dropped)
                // The rest still loads: these are warnings, so a hand edit's mistake is visible in the log.
                issues += dropped.map { StateIssue(file: url.path, message: $0) }
            } else {
                corruptOnDisk = true
                issues.append(StateIssue(file: url.path, message: "Unreadable; starting empty and leaving the file in place"))
            }
        }
        for issue in issues {
            Self.logger.warning("\(issue.file, privacy: .public): \(issue.message, privacy: .public)")
        }
        await state.restoreHostCache(usage: usage, modelCatalogs: catalogs, slashCommands: slashCommands, slashCommandUsage: slashCommandUsage)
        return issues
    }

    /// The entry's age for the on-demand refresh (#826): the older of its windows' and its per-model list's record time.
    func usageUpdatedAt(account: AccountID) -> Date? {
        usage[account].map { $0.modelWeekly == nil ? $0.updatedAt : min($0.updatedAt, $0.modelWeeklyRecordedAt) }
    }

    /// `modelWeekly`: nil keeps the stored per-model list, a list (even empty) replaces it. Each window merges with the
    /// stored one (`merged`); late reports of ended windows alone record nothing, so the stored figures keep their age.
    func recordUsage(_ fiveHour: UsageWindow?, _ sevenDay: UsageWindow?, modelWeekly: [ModelUsageWindow]?, account: AccountID, at date: Date) async {
        let stored = usage[account]
        let fiveHour = Self.sanitized(fiveHour).flatMap { Self.isEnded($0, before: stored?.fiveHour, at: date) ? nil : $0 }
        let sevenDay = Self.sanitized(sevenDay).flatMap { Self.isEnded($0, before: stored?.sevenDay, at: date) ? nil : $0 }
        let modelWeekly = modelWeekly.map(Self.sanitized(models:)).flatMap { models in
            let allEnded = !models.isEmpty && models.allSatisfy { model in
                Self.isEnded(model.window, before: stored?.modelWeekly?.first { $0.name == model.name }?.window, at: date)
            }
            return allEnded ? nil : models
        }
        guard fiveHour != nil || sevenDay != nil || modelWeekly != nil else { return }
        if !Account.isSystem(account), !(await isKnownAccount(account)) { return }
        var entry = usage[account] ?? AccountUsage(updatedAt: date)
        if let fiveHour { entry.fiveHour = Self.merged(entry.fiveHour, fiveHour, at: date) }
        if let sevenDay { entry.sevenDay = Self.merged(entry.sevenDay, sevenDay, at: date) }
        if let modelWeekly {
            let stored = entry.modelWeekly ?? []
            entry.modelWeekly = modelWeekly.map { model in
                var model = model
                model.window = Self.merged(stored.first { $0.name == model.name }?.window, model.window, at: date)
                return model
            }
            entry.modelWeeklyUpdatedAt = date
        } else if entry.modelWeekly != nil, entry.modelWeeklyUpdatedAt == nil {
            // An entry from before 110: the list was recorded with the windows it kept until now.
            entry.modelWeeklyUpdatedAt = entry.updatedAt
        }
        entry.updatedAt = date
        if let old = usage[account], old.fiveHour == entry.fiveHour, old.sevenDay == entry.sevenDay, old.modelWeekly == entry.modelWeekly,
           date.timeIntervalSince(old.updatedAt) < Self.refreshInterval { return }
        guard usage[account] != nil || usage.count < Self.maxAccounts else { return }
        usage[account] = entry
        persist()
        await state.setUsage(account: account, entry)
    }

    /// Reset times this close name the same window (the sources round them differently).
    static let sameWindowTolerance: TimeInterval = 300
    /// A drop this small within one window is the sources disagreeing (#1050); a larger one is news (a provider reset
    /// or raised the limit).
    static let usageNoise = 0.02

    /// What to keep when `new` arrives over `old`: live events and probes report the same window a point apart, so a
    /// small drop keeps the stored window, as does a figure of a window that has ended before the stored one's (`isEnded`).
    static func merged(_ old: UsageWindow?, _ new: UsageWindow, at date: Date) -> UsageWindow {
        guard let old, old.durationMinutes == new.durationMinutes, let oldReset = old.resetsAt, let newReset = new.resetsAt else { return new }
        if isEnded(new, before: old, at: date) { return old }
        let gap = oldReset.timeIntervalSince(newReset)
        let drop = old.utilization - new.utilization
        // The epsilon: 0.95 - 0.93 is a hair over 0.02.
        return abs(gap) <= sameWindowTolerance && drop > 0 && drop <= usageNoise + 1e-9 ? old : new
    }

    /// `new` is of a window that has ended and comes before `old`'s.
    static func isEnded(_ new: UsageWindow, before old: UsageWindow?, at date: Date) -> Bool {
        guard let old, old.durationMinutes == new.durationMinutes, let oldReset = old.resetsAt, let newReset = new.resetsAt else { return false }
        return newReset <= date && oldReset.timeIntervalSince(newReset) > sameWindowTolerance
    }

    /// Records the plan Claude reported for `account` (same rules as usage: an unknown account other than a System
    /// one is ignored, the account cap applies, an equal plan changes nothing). An entry with no window yet takes `date` as its
    /// `updatedAt`; one with windows keeps the time its usage was recorded.
    /// Nil (or nothing usable after `AccountUsage.sanitizedPlan`) means Claude answered without a plan: a stored one is
    /// cleared, and an entry left with neither windows nor plan goes.
    func recordPlan(_ plan: String?, account: AccountID, at date: Date) async {
        let plan = plan.flatMap(AccountUsage.sanitizedPlan)
        if !Account.isSystem(account), !(await isKnownAccount(account)) { return }
        if usage[account]?.plan == plan { return }
        guard let plan else {
            guard var entry = usage[account] else { return }
            entry.plan = nil
            if entry.fiveHour == nil, entry.sevenDay == nil, entry.modelWeekly?.isEmpty ?? true {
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
        if entry.fiveHour == nil, entry.sevenDay == nil, entry.modelWeekly?.isEmpty ?? true { entry.updatedAt = date }
        usage[account] = entry
        persist()
        await state.setUsage(account: account, entry)
    }

    /// Drops an account's usage (the account was removed).
    func removeUsage(account: AccountID) async {
        if usage.removeValue(forKey: account) != nil { persist() }
        await state.removeUsage(account: account)
    }

    func hasCatalog(provider: ProviderID) -> Bool {
        catalogs[provider]?.isEmpty == false
    }

    /// Replaces `provider`'s catalog: sanitized; an empty or equal one changes nothing, and a provider beyond
    /// `maxProviders` is refused.
    func recordCatalog(_ models: [ModelInfo], provider: ProviderID) async {
        let capped = Self.sanitized(models)
        guard !capped.isEmpty, capped != catalogs[provider] else { return }
        guard catalogs[provider] != nil || catalogs.count < Self.maxProviders else { return }
        catalogs[provider] = capped
        persist()
        await state.setModelCatalog(provider: provider, capped)
    }

    /// Whether `provider` has a slash command list stored (a stored account's probe records one only then).
    func hasSlashCommands(provider: ProviderID) -> Bool {
        slashCommands[provider]?.isEmpty == false
    }

    /// `provider`'s host slash commands (a probe's `initialize` answer, run in the daemon home): sanitized; an empty or
    /// equal list changes nothing, and a provider beyond `maxProviders` is refused.
    func recordSlashCommands(_ names: [String], provider: ProviderID) async {
        let names = SlashCommandList.sanitized(names)
        guard !names.isEmpty, names != slashCommands[provider] else { return }
        guard slashCommands[provider] != nil || slashCommands.count < Self.maxProviders else { return }
        slashCommands[provider] = names
        persist()
        await state.setSlashCommands(provider: provider, names)
    }

    /// Descriptions and hints live in the state only (not in the file): a probe at the next start brings them back.
    func recordSlashCommandDetails(_ details: [SlashCommandDetail], provider: ProviderID) async {
        await state.mergeSlashCommandDetails(provider: provider, details)
    }

    /// Whether `name` is a command name `SlashCommandList` keeps as it is (no `/`, not empty or over-long, no control or
    /// format characters): only such a name is counted.
    static func isUsableCommandName(_ name: String) -> Bool {
        SlashCommandList.sanitized([name]) == [name]
    }

    private static func isUsableProviderKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.count <= maxProviderKeyBytes
    }

    /// One run of `name` for `provider` at `date` (#824): its decayed count plus 1 (`SlashCommandUse.recorded`), persisted
    /// and published as the provider's whole map. An unusable name or provider key, or a provider beyond `maxProviders`, is
    /// refused; a new name in a full provider (`SlashCommandList.maxCount`) replaces the least used one.
    func recordSlashCommandUse(_ name: String, provider: ProviderID, at date: Date) async {
        guard Self.isUsableCommandName(name), Self.isUsableProviderKey(provider.rawValue) else { return }
        guard slashCommandUsage[provider] != nil || slashCommandUsage.count < Self.maxProviders else { return }
        var uses = slashCommandUsage[provider] ?? [:]
        if uses[name] == nil, uses.count >= SlashCommandList.maxCount {
            for evicted in Self.leastUsed(uses, count: uses.count - SlashCommandList.maxCount + 1, at: date) { uses[evicted] = nil }
        }
        uses[name] = SlashCommandUse.recorded(uses[name], at: date)
        slashCommandUsage[provider] = uses
        persist()
        await state.setSlashCommandUsage(provider: provider, uses)
    }

    /// The `count` names of `uses` with the lowest score at `date` (ties: the later name first, so the earlier stays).
    private static func leastUsed(_ uses: [String: SlashCommandUse], count: Int, at date: Date) -> [String] {
        uses.map { ($0.key, $0.value.score(at: date)) }
            .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 > $1.0 }
            .prefix(max(0, count)).map(\.0)
    }

    /// A file's usage map: unusable provider keys and command names dropped, at most `SlashCommandList.maxCount` names
    /// per provider (the highest scores, as of their own stamps) and `maxProviders` providers (Claude first, then by id).
    static func sanitized(usage map: [String: [String: SlashCommandUse]], dropped: inout [String]) -> [ProviderID: [String: SlashCommandUse]] {
        var result: [ProviderID: [String: SlashCommandUse]] = [:]
        for (key, uses) in map.sorted(by: { $0.key < $1.key }) {
            guard isUsableProviderKey(key) else {
                dropped.append("slashCommandUsage: dropped provider \"\(key.prefix(16))\" (empty or over-long provider id)")
                continue
            }
            var kept = uses.filter { isUsableCommandName($0.key) }
            if kept.count < uses.count { dropped.append("slashCommandUsage: dropped \(uses.count - kept.count) unusable name(s) of provider \"\(key)\"") }
            if kept.count > SlashCommandList.maxCount {
                let latest = kept.values.map(\.at).max() ?? .distantPast
                for name in leastUsed(kept, count: kept.count - SlashCommandList.maxCount, at: latest) { kept[name] = nil }
                dropped.append("slashCommandUsage: kept the \(SlashCommandList.maxCount) most used commands of provider \"\(key)\"")
            }
            if !kept.isEmpty { result[ProviderID(key)] = kept }
        }
        return result.cappedClaudeFirst(maxProviders)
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
                version: Self.fileVersion, usage: usage,
                modelCatalogs: Dictionary(uniqueKeysWithValues: catalogs.map { ($0.key.rawValue, $0.value) }),
                slashCommands: Dictionary(uniqueKeysWithValues: slashCommands.map { ($0.key.rawValue, $0.value) }),
                contextWindows: contextWindows,
                slashCommandUsage: Dictionary(uniqueKeysWithValues: slashCommandUsage.map { ($0.key.rawValue, $0.value) })
            )
            try PercolatorJSON.encoder().encode(file).write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Couldn't write \(self.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension Dictionary where Key == ProviderID {
    /// At most `limit` entries: Claude's first, then by provider id.
    func cappedClaudeFirst(_ limit: Int) -> [ProviderID: Value] {
        guard count > limit else { return self }
        let order = keys.sorted { lhs, rhs in
            if (lhs == .claude) != (rhs == .claude) { return lhs == .claude }
            return lhs < rhs
        }
        return Dictionary(uniqueKeysWithValues: order.prefix(limit).compactMap { key in self[key].map { (key, $0) } })
    }
}
