import Foundation
import PercolatorProtocol
import SlotsClient
import Synchronization

/// Serializes the daemon's writers of the global `config.json` (`RemoteConfigWriter`, `HostSettingsService`): each is a
/// read-modify-write, and two at once would lose one's change.
enum GlobalConfigWrites {
    private static let lock = Mutex(())

    static func run(_ body: () throws -> Void) throws {
        try lock.withLock { _ in try body() }
    }
}

/// `host.setSetting` (#212): edits one allowlisted host setting and publishes the result (`host.settings`,
/// `Snapshot.hostSettings`). Config keys go through `ConfigFileEditor` to the global `config.json` (comments and other
/// keys kept); pool budgets and cores per build through `xcslot budget|cores` (`SlotMonitor`). Every write, then a re-resolve and a
/// publish; resolves run one at a time in call order, so the last value published reflects every write before it.
actor HostSettingsService {
    /// The read-only parts of `HostSettings`, asked on each resolve.
    struct Probes: Sendable {
        var appleModelAvailable: @Sendable () async -> Bool?
        var userShimsInstalled: @Sendable () async -> Bool?
        /// The CLI settings files whose edit can change a CLI default (#668): watched with a `watching`; an edit runs
        /// `onCLIFilesChanged`.
        var cliDefaultsFiles: @Sendable () async -> [URL] = { [] }
        /// The Mac's computer name, the host's default name (#974); nil = unknown.
        var computerName: @Sendable () -> String? = { nil }
        /// Behind `userShimsInstalled` when it answers without waiting: the daemon re-resolves on its changes.
        var userShims: UserShimsProbe?

        static let none = Probes(appleModelAvailable: { nil }, userShimsInstalled: { nil })
        /// The real ones: FoundationModels availability; `xcslot shims status` of the user's shims dir (the bundled
        /// `xcslot` in the daemon process's env: never the injected one, which may never answer; nil without one), read
        /// behind (`UserShimsProbe`, one per access). The CLI defaults come from the daemon (`Daemon.makeHostSettings`),
        /// which knows the agents' environment.
        static var system: Probes {
            let shims = UserShimsProbe(control: XcslotHelper.url.map { XcslotShimsControl(binary: $0) })
            return Probes(
                appleModelAvailable: { SystemOnDeviceNameModel.availableNow },
                userShimsInstalled: { await shims.read() }, computerName: { HostName.systemComputerName() }, userShims: shims)
        }
    }

    /// What a valid `host.setSetting` changes.
    enum Edit: Equatable, Sendable {
        /// A key path in the global `config.json`; nil removes it.
        case config([String], ConfigFileEditor.JSONValue?)
        case poolBudget(pool: String, budget: Int)
        case coresPerBuild(SlotsCoresPerBuild)
        /// A retired key an older client still sends (`browser.publicSites`, #1240): accepted, nothing written.
        case ignored
    }

    static let maxModels = 8
    static let maxModelBytes = 128
    static let maxInstructionsBytes = 4096

    private let configFile: URL
    private let loader: ConfigLoader
    private let setPoolBudget: @Sendable (String, Int) async throws -> Void
    private let setCoresPerBuild: @Sendable (SlotsCoresPerBuild) async throws -> Void
    /// The pools a budget may be set for (`SlotMonitor.poolNames`: `xcode`, `vm` and every pool in the store).
    private let knownPools: @Sendable () async -> Set<String>
    private let probes: Probes
    /// The host's providers as last checked (`AgentSupervisor.providers`): what agent default efforts and modes are
    /// checked against.
    private let providers: @Sendable () async -> [ProviderInfo]
    /// What `host.setUserShims` runs `xcslot` through, in the daemon's store environment (nil: no `xcslot`).
    private let userShimsControl: @Sendable () async -> (any ShimsControl)?
    private let publish: @Sendable (HostSettings) async -> Void
    private var resolving: Task<Void, Never>?
    /// The last `xcslot` setting write (budget, cores per build): the next one waits for it.
    private var slotsWrite: Task<ProtocolError?, Never>?
    private let watching: (any FileWatching)?
    private let watchClock: any Clock<Duration>
    /// Made on the first resolve (with a `watching`); follows `Probes.cliDefaultsFiles` on every resolve.
    private var filesWatcher: SettingsFilesWatcher?
    private var stopped = false
    /// What each provider's CLI applies with no flag, as its probe last read it (#668); nil until one did.
    private var cliDefaults: [ProviderID: AgentSettings]?
    /// What a CLI settings file edit runs (the daemon: probe the CLIs again); default: re-resolve.
    private var cliFilesChanged: (@Sendable () async -> Void)?

    init(
        configFile: URL, loader: ConfigLoader, setPoolBudget: @escaping @Sendable (String, Int) async throws -> Void,
        knownPools: @escaping @Sendable () async -> Set<String>, probes: Probes = .none,
        providers: @escaping @Sendable () async -> [ProviderInfo] = { [] }, watching: (any FileWatching)? = nil,
        watchClock: any Clock<Duration> = ContinuousClock(),
        userShimsControl: @escaping @Sendable () async -> (any ShimsControl)? = { nil },
        setCoresPerBuild: @escaping @Sendable (SlotsCoresPerBuild) async throws -> Void = { _ in },
        publish: @escaping @Sendable (HostSettings) async -> Void
    ) {
        self.watching = watching
        self.watchClock = watchClock
        self.configFile = configFile
        self.loader = loader
        self.setPoolBudget = setPoolBudget
        self.setCoresPerBuild = setCoresPerBuild
        self.knownPools = knownPools
        self.probes = probes
        self.providers = providers
        self.userShimsControl = userShimsControl
        self.publish = publish
    }

    /// The settings as the global config and the probes say now (the CLI settings files watched from here on).
    func current() async -> HostSettings {
        let config = loader.load(repositoryRoot: nil).config
        await watchCLIFiles(await probes.cliDefaultsFiles())
        return HostSettings(
            autoName: HostSettings.AutoName(
                enabled: config.autoName.enabled, model: config.autoName.models, instructions: config.autoName.instructions,
                references: config.autoName.references.map(\.pattern)
            ),
            xcslotShims: config.xcslot.shims, userShimsInstalled: await probes.userShimsInstalled(),
            appleModelAvailable: await probes.appleModelAvailable(),
            binaryPaths: Self.binaryPaths(config), agentDefaults: config.hostAgentDefaults.filter { HostSettingKey.agentDefaultProviders.contains($0.key) },
            cliDefaults: cliDefaults, legacyAgentDefaults: Self.legacyAgentDefaults(config),
            autoCompactAfter: config.autoCompactAfter, idleCompaction: config.idleCompaction,
            autoResumeOnLimit: config.autoResumeOnLimit, planApproval: config.planApproval, maxLiveChildren: config.maxLiveChildren,
            name: HostName.resolve(configured: config.hostName, computerName: probes.computerName()),
            xcslotSimIsolation: config.xcslot.simIsolation, xcslotSimIdleShutdownMinutes: config.xcslot.simIdleShutdownMinutes,
            pushAwayAfterMinutes: config.pushAwayAfterMinutes, pushLockCountsAsAway: config.pushLockCountsAsAway,
            xcslotSimBootCap: config.xcslot.simBootCap,
            xcslotSimBootCapAuto: ResolvedXcslot.autoSimBootCap(physicalMemory: ProcessInfo.processInfo.physicalMemory),
            simulatorServices: SimulatorServiceSettings(global: config.simulatorServices).services(drift: nil),
            keepAwake: config.keepAwake, panelRefresh: config.panelRefresh.isEmpty ? nil : config.panelRefresh,
            panelEvery: config.panelEvery.isEmpty ? nil : config.panelEvery,
            panelProps: config.panelProps.isEmpty ? nil : config.panelProps,
            simulatorsMuteDuringTests: config.simulatorsMuteDuringTests, issuePrompt: config.issuePrompt,
            browserSleepTabs: config.browserSleepTabs, browserMemoryLimitGB: config.browserMemoryLimitGB,
            browserMemoryLimitAutoGB: BrowserSleepPolicy.automaticMemoryLimitGB(), browserIssueSection: config.browserIssueSection
        )
    }

    /// The global `agent.*` (legacy, #668), nil when none is set.
    static func legacyAgentDefaults(_ config: ResolvedConfig) -> AgentSettings? {
        let legacy = AgentSettings(model: config.agentModel, effort: config.agentEffort, permissionMode: config.permissionMode)
        return legacy.isEmpty ? nil : legacy
    }

    /// The info a provider's default effort and mode are checked against: Claude's own unless unavailable or unknown
    /// (then nil = its built-in lists, as the pickers offer them), another provider's as listed (nil = unknown).
    static func checkingInfo(_ provider: ProviderID, _ providers: [ProviderInfo]) -> ProviderInfo? {
        let info = providers.first { $0.id == provider }
        return provider == .claude && info?.available != true ? nil : info
    }

    /// The configured `<provider>.binaryPath`s, the set ones only.
    static func binaryPaths(_ config: ResolvedConfig) -> [ProviderID: String] {
        var paths: [ProviderID: String] = [:]
        for provider in HostSettingKey.binaryPathProviders {
            if let path = configuredBinaryPath(provider, in: config), !path.isEmpty { paths[provider] = path }
        }
        return paths
    }

    /// The config field behind `<provider>.binaryPath`.
    private static func configuredBinaryPath(_ provider: ProviderID, in config: ResolvedConfig) -> String? {
        switch provider {
        case .claude: config.claudeBinaryPath
        case .codex: config.codexBinaryPath
        default: nil
        }
    }

    /// Keeps the watch on the CLI settings files the probe named (none without a `watching`, or once stopped).
    private func watchCLIFiles(_ files: [URL]) async {
        guard let watching, !stopped else { return }
        let watcher: SettingsFilesWatcher
        if let filesWatcher {
            watcher = filesWatcher
        } else {
            watcher = SettingsFilesWatcher(watching: watching, clock: watchClock) { [weak self] in await self?.cliFilesEdited() }
            filesWatcher = watcher
        }
        await watcher.watch(files)
    }

    /// A provider's CLI defaults as its probe read them (#668); a change re-resolves and publishes.
    func recordCLIDefaults(_ settings: AgentSettings, provider: ProviderID) async {
        guard cliDefaults?[provider] != settings else { return }
        cliDefaults = (cliDefaults ?? [:]).merging([provider: settings]) { _, new in new }
        await refresh()
    }

    /// What a CLI settings file edit runs from now on.
    func onCLIFilesChanged(_ action: @escaping @Sendable () async -> Void) {
        cliFilesChanged = action
    }

    private func cliFilesEdited() async {
        guard !stopped else { return }
        if let cliFilesChanged { await cliFilesChanged() } else { await refresh() }
    }

    /// Ends the CLI settings file watch (daemon stop).
    func stop() async {
        stopped = true
        await filesWatcher?.stop()
        filesWatcher = nil
    }

    /// Resolves and publishes (the store publishes `host.settings` only on change). Chained: a call returns once its own
    /// resolve, started after every earlier one finished, was published.
    func refresh() async {
        await resolve(into: publish)
    }

    /// The first resolve (`Daemon.start`, into a silent restore), chained like `refresh` so it can't overwrite a newer one.
    func seed(_ restore: @escaping @Sendable (HostSettings) async -> Void) async {
        await resolve(into: restore)
    }

    private func resolve(into sink: @escaping @Sendable (HostSettings) async -> Void) async {
        guard !stopped else { return }
        let previous = resolving
        let task = Task {
            await previous?.value
            await sink(await current())
        }
        resolving = task
        await task.value
    }

    /// `host.setUserShims` (#1011): `xcslot shims install|uninstall` for the user's shim directory, in the daemon's store
    /// environment (the scripts bake it in, so the shims queue into this daemon's home), then the probe reads again and the
    /// settings are published. A file there that isn't xcslot's (`foreignFile`) is `invalidRequest` with xcslot's message;
    /// anything else, or no `xcslot`, `internalError`.
    func setUserShims(installed: Bool) async throws(ProtocolError) {
        guard let control = await userShimsControl() else {
            throw ProtocolError(code: .internalError, message: "The shims can't be changed: xcslot isn't available")
        }
        let output = await control.run(installed ? .installUser : .uninstallUser)
        let failure = installed
            ? Self.userShimsFailure(output, kind: SlotsShims.kind, as: SlotsShims.self)
            : Self.userShimsFailure(output, kind: SlotsShimsRemoved.kind, as: SlotsShimsRemoved.self)
        if let failure { throw failure }
        await probes.userShims?.reload()
        await refresh()
    }

    private static func userShimsFailure<Document: Decodable & Sendable & Equatable>(
        _ output: Data?, kind: String, as _: Document.Type
    ) -> ProtocolError? {
        guard let output else { return ProtocolError(code: .internalError, message: "xcslot couldn't be run") }
        switch SlotsQueueReply<Document>.decode(output, kind: kind) {
        case .value: return nil
        case .error(let error):
            return ProtocolError(code: error.code == .foreignFile ? .invalidRequest : .internalError, message: error.message)
        case .unsupported(let api): return ProtocolError(code: .internalError, message: "xcslot answered api \(api)")
        case .malformed: return ProtocolError(code: .internalError, message: "xcslot's answer was unreadable")
        }
    }

    /// Validates, writes, then refreshes. `invalidRequest` for an unknown key or pool, or a bad value (nothing written);
    /// `configFileInvalid` when `config.json` can't be edited (untouched); `internalError` for I/O.
    func set(_ params: HostSettingParams) async throws(ProtocolError) {
        let global = loader.loadWithTrust(repositoryRoot: nil, approvedHash: nil).layers.global
        try await apply(try Self.edit(
            for: params, existingReferences: global?.sessions?.autoName?.references ?? [], providers: await providers(), panels: global?.panels))
    }

    private func apply(_ edit: Edit) async throws(ProtocolError) {
        switch edit {
        case let .config(keyPath, value):
            let file = configFile
            do {
                // A fresh global config is private (it can hold remote and account settings); an existing one keeps its mode.
                try GlobalConfigWrites.run {
                    if value == nil, keyPath.first == "panels" {
                        // #1429: no empty `panels` tables left behind by an unset.
                        try ConfigFileEditor.apply(file: file, newFileMode: 0o600) { text in [(Self.prunedKeyPath(keyPath, in: text), nil)] }
                    } else {
                        try ConfigFileEditor.apply(file: file, keyPath: keyPath, value: value, newFileMode: 0o600)
                    }
                }
            } catch let error as ConfigFileEditor.EditError {
                throw SessionManager.protocolError(error, file: file)
            } catch {
                throw ProtocolError(code: .internalError, message: "Couldn't write \(file.lastPathComponent): \(error)")
            }
        case let .poolBudget(pool, budget):
            try await chained { () async throws(ProtocolError) in try await self.writeBudget(pool: pool, budget: budget) }
        case let .coresPerBuild(setting):
            try await chained { () async throws(ProtocolError) in try await self.writeCoresPerBuild(setting) }
        case .ignored:
            return
        }
        await refresh()
    }

    /// The key path an unset of `keyPath` removes so no table is left empty: the highest ancestor whose only member is on
    /// the path (never the root). `text` unreadable → `keyPath` itself (the editor reports it).
    static func prunedKeyPath(_ keyPath: [String], in text: String) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .json5Allowed) as? [String: Any] else { return keyPath }
        var tables: [[String: Any]] = [root]
        for key in keyPath.dropLast() {
            guard let next = tables.last?[key] as? [String: Any] else { return keyPath }
            tables.append(next)
        }
        var depth = keyPath.count
        // `tables[d]` is the table at `keyPath[..<d]`; drop it whole while the path's key is all it holds.
        while depth > 1, Set(tables[depth - 1].keys) == [keyPath[depth - 1]] { depth -= 1 }
        return Array(keyPath[..<depth])
    }

    /// Chained in call order: each write (and the pool lookup) runs its own `xcslot`.
    private func chained(_ body: @escaping @Sendable () async throws(ProtocolError) -> Void) async throws(ProtocolError) {
        let previous = slotsWrite
        let write = Task { () -> ProtocolError? in
            _ = await previous?.value
            do throws(ProtocolError) {
                try await body()
                return nil
            } catch {
                return error
            }
        }
        slotsWrite = write
        if let error = await write.value { throw error }
    }

    private func writeCoresPerBuild(_ setting: SlotsCoresPerBuild) async throws(ProtocolError) {
        do {
            try await setCoresPerBuild(setting)
        } catch let error as ProtocolError {
            throw error
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't write the cores per build: \(error)")
        }
    }

    private func writeBudget(pool: String, budget: Int) async throws(ProtocolError) {
        guard await knownPools().contains(pool) else { throw ProtocolError(code: .invalidRequest, message: "No pool \(pool)") }
        do {
            try await setPoolBudget(pool, budget)
        } catch let error as ProtocolError {
            throw error
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't write the \(pool) budget: \(error)")
        }
    }

    // MARK: Validation

    /// A setting of `panel` in the global config (#1418, #1429, #1486); unset removes the key (`set` prunes the tables it
    /// leaves empty) and the panel's manifest decides.
    private static func panelEdit(
        _ field: PanelSettingField, panel: String, saved: PanelsConfig?, _ params: HostSettingParams
    ) throws(ProtocolError) -> Edit {
        let value = try panelValue(field, panel: panel, params.value, saved: saved?.byName[panel]?.props, key: params.key)
        return .config(panelKeyPath(panel, field), value)
    }

    /// Where a config file holds `field` of `panel` (ADR 0058): the same path in every layer.
    static func panelKeyPath(_ panel: String, _ field: PanelSettingField) -> [String] {
        switch field {
        case .refresh: ["panels", panel, "refresh"]
        case .every: ["panels", panel, "every"]
        case .prop(let name): ["panels", panel, "props", name]
        }
    }

    /// THE check of a panel setting before it is written to any layer; nil = unset. `refresh` a mode, `every` whole seconds in
    /// `panelEveryRange`, a prop any JSON but null, the panel's values in that file (`saved`) together within
    /// `PanelProp.maxValueBytes`. Whether a value fits its prop is judged where it is read (`PanelProp.value(nearest:)`): the
    /// panel may change after. `key` names the setting in a refusal.
    static func panelValue(
        _ field: PanelSettingField, panel: String, _ value: HostSettingValue, saved: [String: JSONValue]?, key: String
    ) throws(ProtocolError) -> ConfigFileEditor.JSONValue? {
        guard (try? PanelTabs.validate(name: panel)) != nil else { throw invalid("\(panel) isn't a panel name") }
        if case .prop(let name) = field, !PanelProp.isValid(name: name) { throw invalid("\(name) isn't a prop name") }
        switch (field, value) {
        case (_, .unset): return nil
        case (.refresh, .string(let text)):
            guard let mode = PanelRefreshMode(rawValue: text) else {
                throw invalid("\(key) is \(PanelRefreshMode.allCases.map(\.rawValue).joined(separator: ", ")) or unset")
            }
            return .string(mode.rawValue)
        case (.every, .int(let seconds)):
            guard panelEveryRange.contains(seconds) else {
                throw invalid("\(key) is \(panelEveryRange.lowerBound)...\(panelEveryRange.upperBound) seconds or unset")
            }
            return .int(seconds)
        case (.prop(let name), .json(let value)) where value != .null:
            var values = saved ?? [:]
            values[name] = value
            guard PanelTab.fits(values) else { throw invalid("A panel's prop values hold at most \(PanelProp.maxValueBytes) bytes") }
            return configValue(value)
        default: throw invalid("\(key) doesn't take \(describe(value))")
        }
    }

    static func configValue(_ value: JSONValue) -> ConfigFileEditor.JSONValue {
        switch value {
        case .null: .null
        case .bool(let flag): .bool(flag)
        case .number(let number): Int(exactly: number).map { .int($0) } ?? .number(number)
        case .string(let text): .string(text)
        case .array(let items): .array(items.map(configValue))
        case .object(let members): .object(members.sorted { $0.key < $1.key }.map { ($0.key, configValue($0.value)) })
        }
    }

    /// `panels.every` bounds in seconds: `PanelRefreshSpec`'s clamp (10 s to a day).
    static let panelEveryRange = 10...86_400

    /// Pure: the change `params` asks for, or `invalidRequest`. `existingReferences` = the global layer's, whose `label`
    /// and `resolve` stay with a pattern that is kept; `providers` = the host's, for agent default efforts and
    /// modes; `panels` = the global layer's, whose prop values count towards a panel's limit.
    static func edit(
        for params: HostSettingParams, existingReferences: [ReferenceConfig] = [], providers: [ProviderInfo] = [], panels: PanelsConfig? = nil
    ) throws(ProtocolError) -> Edit {
        let key = params.key
        if let target = HostSettingKey.agentDefault(fromKey: key) {
            return try agentDefaultEdit(target, params.value, key: key, providers: providers)
        }
        if let id = HostSettingKey.simulatorService(fromKey: key) {
            // #1323: the global layer of `simulators.services`; unset = back to the built-in default.
            guard SlotsSimServices.isKnown(id) else {
                throw invalid("\(id) isn't a simulator service id (\(SlotsSimServices.ids.joined(separator: ", ")))")
            }
            switch params.value {
            case .bool(let keep): return .config(["simulators", "services", id], .bool(keep))
            case .unset: return .config(["simulators", "services", id], nil)
            default: throw invalid("\(key) doesn't take \(describe(params.value))")
            }
        }
        if let panel = HostSettingKey.panelRefresh(fromKey: key) {
            return try panelEdit(.refresh, panel: panel, saved: panels, params)
        }
        if let panel = HostSettingKey.panelEvery(fromKey: key) {
            return try panelEdit(.every, panel: panel, saved: panels, params)
        }
        if let target = HostSettingKey.panelProp(fromKey: key) {
            return try panelEdit(.prop(target.prop), panel: target.panel, saved: panels, params)
        }
        switch (key, params.value) {
        case (HostSettingKey.autoNameEnabled, .bool(let value)):
            return .config(["sessions", "autoName", "enabled"], .bool(value))
        case (HostSettingKey.autoNameModel, .string(let model)):
            return .config(["sessions", "autoName", "model"], .string(try validModel(model)))
        case (HostSettingKey.autoNameModel, .strings(let models)):
            guard !models.isEmpty else { throw invalid("\(key) needs at least one model") }
            guard models.count <= maxModels else { throw invalid("\(key) takes at most \(maxModels) models") }
            let checked = try models.map { model throws(ProtocolError) in try validModel(model) }
            return .config(["sessions", "autoName", "model"], checked.count == 1 ? .string(checked[0]) : .array(checked.map { .string($0) }))
        case (HostSettingKey.autoNameInstructions, .string(let text)):
            guard text.utf8.count <= maxInstructionsBytes else { throw invalid("\(key) is over \(maxInstructionsBytes) bytes") }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return .config(["sessions", "autoName", "instructions"], trimmed.isEmpty ? nil : .string(text))
        case (HostSettingKey.autoNameInstructions, .unset):
            return .config(["sessions", "autoName", "instructions"], nil)
        case (HostSettingKey.autoNameReferences, .strings(let patterns)):
            return .config(["sessions", "autoName", "references"], .array(try references(patterns, existing: existingReferences)))
        case (HostSettingKey.autoCompactAfter, .int(let tokens)):
            guard AutoCompactRules.isValid(tokens) else {
                throw invalid("\(key) is 0 (off) or \(AutoCompactRules.range.lowerBound)...\(AutoCompactRules.range.upperBound)")
            }
            return .config(["agent", "autoCompactAfter"], .int(tokens))
        case (HostSettingKey.autoCompactAfter, .unset):
            return .config(["agent", "autoCompactAfter"], nil)
        case (HostSettingKey.idleCompaction, .bool(let value)):
            return .config(["agent", "idleCompaction"], .bool(value))
        case (HostSettingKey.idleCompaction, .unset):
            return .config(["agent", "idleCompaction"], nil)
        case (HostSettingKey.autoResumeOnLimit, .bool(let value)):
            return .config(["agent", "autoResumeOnLimit"], .bool(value))
        case (HostSettingKey.autoResumeOnLimit, .unset):
            return .config(["agent", "autoResumeOnLimit"], nil)
        case (HostSettingKey.issuePrompt, .string(let text)):
            guard text.utf8.count <= IssuePrompt.maxTemplateBytes else { throw invalid("\(key) is over \(IssuePrompt.maxTemplateBytes) bytes") }
            return .config(["sessions", "issuePrompt"], IssuePrompt.template(text).map { .string($0) })
        case (HostSettingKey.issuePrompt, .unset):
            return .config(["sessions", "issuePrompt"], nil)
        case (HostSettingKey.simulatorsMuteDuringTests, .bool(let value)):
            return .config(["simulators", "muteDuringTests"], .bool(value))
        case (HostSettingKey.simulatorsMuteDuringTests, .unset):
            return .config(["simulators", "muteDuringTests"], nil)
        case (HostSettingKey.browserSleepTabs, .bool(let value)):
            return .config(["browser", "sleepTabs"], .bool(value))
        case (HostSettingKey.browserSleepTabs, .unset):
            return .config(["browser", "sleepTabs"], nil)
        case (HostSettingKey.browserIssueSection, .bool(let value)):
            return .config(["browser", "issueSection"], .bool(value))
        case (HostSettingKey.browserIssueSection, .unset):
            return .config(["browser", "issueSection"], nil)
        case (HostSettingKey.browserMemoryLimitGB, .int(let limit)):
            let range = ResolvedConfig.browserMemoryLimitRange
            guard range.contains(limit) else { throw invalid("\(key) is \(range.lowerBound) (no limit)...\(range.upperBound)") }
            return .config(["browser", "memoryLimitGB"], .int(limit))
        case (HostSettingKey.browserMemoryLimitGB, .unset):
            return .config(["browser", "memoryLimitGB"], nil)
        case (HostSettingKey.planApproval, .string(let mode)):
            guard PlanApproval(rawValue: mode) != nil else { throw invalid("\(key) is ask or allow") }
            return .config(["sessions", "planApproval"], .string(mode))
        case (HostSettingKey.planApproval, .unset):
            return .config(["sessions", "planApproval"], nil)
        case (HostSettingKey.historyAccess, .string(let mode)):
            guard HistoryAccess(rawValue: mode) != nil else { throw invalid("\(key) is host, project or off") }
            return .config(["agent", "historyAccess"], .string(mode))
        case (HostSettingKey.historyAccess, .unset):
            return .config(["agent", "historyAccess"], nil)
        case (HostSettingKey.maxLiveChildren, .int(let cap)):
            guard LiveChildrenCap.range.contains(cap) else { throw invalid("\(key) is \(LiveChildrenCap.range.lowerBound)...\(LiveChildrenCap.range.upperBound)") }
            return .config(["sessions", "maxLiveChildren"], .int(cap))
        case (HostSettingKey.maxLiveChildren, .unset):
            return .config(["sessions", "maxLiveChildren"], nil)
        case (HostSettingKey.browserPublicSites, .string), (HostSettingKey.browserPublicSites, .unset):
            // 26.1 clients' Settings > Browser sites (#962); no site approval since #1240.
            return .ignored
        case (HostSettingKey.hostName, .string(let name)):
            return .config(["host", "name"], HostName.cleaned(name).map { .string($0) })
        case (HostSettingKey.hostName, .unset):
            return .config(["host", "name"], nil)
        case (HostSettingKey.keepAwake, .bool(let value)):
            return .config(["host", "keepAwake"], .bool(value))
        case (HostSettingKey.keepAwake, .unset):
            return .config(["host", "keepAwake"], nil)
        case (HostSettingKey.xcslotShims, .bool(let value)):
            return .config(["xcslot", "shims"], .bool(value))
        case (HostSettingKey.xcslotCoresPerBuild, .unset):
            return .coresPerBuild(.auto)
        case (HostSettingKey.xcslotCoresPerBuild, .string(let text)):
            guard let setting = SlotsCoresPerBuild(text: text), setting == .all || setting == .fair else {
                throw invalid("\(key) is all, fair or a number")
            }
            return .coresPerBuild(setting)
        case (HostSettingKey.xcslotCoresPerBuild, .int(let count)):
            let range = SlotsCoresPerBuild.range
            guard range.contains(count) else { throw invalid("\(key) is \(range.lowerBound)...\(range.upperBound)") }
            return .coresPerBuild(.cores(count))
        case (HostSettingKey.xcslotSimIsolation, .bool(let value)):
            return .config(["xcslot", "simIsolation"], .bool(value))
        case (HostSettingKey.xcslotSimIdleShutdownMinutes, .int(let minutes)):
            let range = ResolvedXcslot.simIdleShutdownRange
            guard range.contains(minutes) else { throw invalid("\(key) is \(range.lowerBound) (off)...\(range.upperBound)") }
            return .config(["xcslot", "simIdleShutdownMinutes"], .int(minutes))
        case (HostSettingKey.xcslotSimIdleShutdownMinutes, .unset):
            return .config(["xcslot", "simIdleShutdownMinutes"], nil)
        case (HostSettingKey.xcslotSimBootCap, .int(let cap)):
            let range = ResolvedXcslot.simBootCapRange
            guard range.contains(cap) else { throw invalid("\(key) is \(range.lowerBound) (off)...\(range.upperBound)") }
            return .config(["xcslot", "simBootCap"], .int(cap))
        case (HostSettingKey.xcslotSimBootCap, .unset):
            return .config(["xcslot", "simBootCap"], nil)
        case (HostSettingKey.pushAwayAfterMinutes, .int(let minutes)):
            let range = PushAwayRules.minutesRange
            guard range.contains(minutes) else { throw invalid("\(key) is \(range.lowerBound)...\(range.upperBound)") }
            return .config(["push", "awayAfterMinutes"], .int(minutes))
        case (HostSettingKey.pushAwayAfterMinutes, .unset):
            return .config(["push", "awayAfterMinutes"], nil)
        case (HostSettingKey.pushLockCountsAsAway, .bool(let value)):
            return .config(["push", "lockCountsAsAway"], .bool(value))
        case (HostSettingKey.pushLockCountsAsAway, .unset):
            return .config(["push", "lockCountsAsAway"], nil)
        case (HostSettingKey.agentModel, .string(let text)):
            // #814: replace or clear the legacy model a refused turn came from; blank removes it.
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .config(["agent", "model"], nil) }
            let model = try validModel(trimmed)
            if let problem = AgentSettings(model: model).validationError() { throw invalid("\(key): \(problem)") }
            return .config(["agent", "model"], .string(model))
        case (HostSettingKey.agentModel, .unset):
            return .config(["agent", "model"], nil)
        case (_, .string(let path)) where binaryPathProvider(of: key) != nil:
            return .config([binaryPathProvider(of: key)?.rawValue ?? "", "binaryPath"], try validBinaryPath(path, key: key).map { .string($0) })
        case (_, .unset) where binaryPathProvider(of: key) != nil:
            return .config([binaryPathProvider(of: key)?.rawValue ?? "", "binaryPath"], nil)
        default:
            guard let pool = HostSettingKey.pool(fromBudgetKey: key) else {
                if knownKeys.contains(key) { throw invalid("\(key) doesn't take \(describe(params.value))") }
                throw invalid("\(key) isn't a host setting")
            }
            guard SlotsPools.isValidName(pool) else { throw invalid("\(pool) isn't a valid pool name") }
            guard case .int(let budget) = params.value else { throw invalid("\(key) takes a number") }
            let most = SlotsPools.maxBudget(for: pool)
            guard (1...most).contains(budget) else { throw invalid("\(key) must be 1...\(most)") }
            return .poolBudget(pool: pool, budget: budget)
        }
    }

    /// `<provider>.<field>` (#668): a string (trimmed; blank removes) the provider accepts, or
    /// unset.
    private static func agentDefaultEdit(
        _ target: HostSettingKey.AgentDefault, _ value: HostSettingValue, key: String, providers: [ProviderInfo]
    ) throws(ProtocolError) -> Edit {
        let path = [target.provider.rawValue, target.field.rawValue]
        let text: String
        switch value {
        case .unset: return .config(path, nil)
        case .string(let string): text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        default: throw invalid("\(key) doesn't take \(describe(value))")
        }
        guard !text.isEmpty else { return .config(path, nil) }
        let info = checkingInfo(target.provider, providers)
        let name = info?.displayName ?? target.provider.rawValue
        switch target.field {
        case .model:
            let model = try validModel(text)
            if let problem = AgentSettings(model: model).validationError() { throw invalid("\(key): \(problem)") }
            return .config(path, .string(model))
        case .effort, .permissionMode:
            guard info != nil || target.provider == .claude else { throw invalid("\(name) hasn't been checked on this host yet") }
            let settings = target.field == .effort ? AgentSettings(effort: text) : AgentSettings(permissionMode: text)
            if let problem = settings.validationError(for: info) { throw invalid("\(name): \(problem)") }
            return .config(path, .string(text))
        }
    }

    private static let knownKeys: Set<String> = Set([
        HostSettingKey.autoNameEnabled, HostSettingKey.autoNameModel, HostSettingKey.autoNameInstructions,
        HostSettingKey.autoNameReferences, HostSettingKey.xcslotShims, HostSettingKey.xcslotCoresPerBuild, HostSettingKey.autoCompactAfter,
        HostSettingKey.idleCompaction, HostSettingKey.autoResumeOnLimit, HostSettingKey.planApproval, HostSettingKey.maxLiveChildren, HostSettingKey.agentModel,
        HostSettingKey.historyAccess, HostSettingKey.simulatorsMuteDuringTests, HostSettingKey.issuePrompt, HostSettingKey.browserSleepTabs,
        HostSettingKey.browserMemoryLimitGB, HostSettingKey.browserIssueSection,
        HostSettingKey.browserPublicSites, HostSettingKey.hostName, HostSettingKey.keepAwake, HostSettingKey.xcslotSimIsolation,
        HostSettingKey.xcslotSimIdleShutdownMinutes, HostSettingKey.pushAwayAfterMinutes, HostSettingKey.pushLockCountsAsAway,
    ]).union(HostSettingKey.binaryPathProviders.map(HostSettingKey.binaryPath))

    /// The provider whose binary path `key` names (`HostSettingKey.binaryPathProviders`), else nil.
    static func binaryPathProvider(of key: String) -> ProviderID? {
        HostSettingKey.binaryPathProviders.first { HostSettingKey.binaryPath($0) == key }
    }

    /// Whether `key` names a provider's binary path (a change re-checks the providers, #457).
    static func isBinaryPathKey(_ key: String) -> Bool { binaryPathProvider(of: key) != nil }

    /// Whether `key` names a model the agents resolve (`agent.model`, `<provider>.model`): a change re-resolves the agents
    /// whose model was refused (#814), so a fix written there reaches them.
    static func isModelKey(_ key: String) -> Bool {
        key == HostSettingKey.agentModel || HostSettingKey.agentDefault(fromKey: key)?.field == .model
    }

    /// A binary path as written (#457): trimmed; blank removes it (nil); else absolute or `~`-relative, at most
    /// `maxBinaryPathBytes`, no control characters.
    private static func validBinaryPath(_ path: String, key: String) throws(ProtocolError) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.utf8.count <= maxBinaryPathBytes else { throw invalid("\(key) is over \(maxBinaryPathBytes) bytes") }
        guard !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw invalid("\(key) can't contain control characters")
        }
        guard trimmed.hasPrefix("/") || trimmed == "~" || trimmed.hasPrefix("~/") else {
            throw invalid("\(key) must be an absolute path or start with ~/")
        }
        return trimmed
    }

    static let maxBinaryPathBytes = 1024

    private static func invalid(_ message: String) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: message)
    }

    private static func describe(_ value: HostSettingValue) -> String {
        switch value {
        case .bool: "a boolean"
        case .int: "a number"
        case .string: "a string"
        case .strings: "a list"
        case .json: "JSON"
        case .unset: "unset"
        }
    }

    /// Trimmed, non-empty, short, no control characters, no leading `-` (a model id could be read as an option).
    private static func validModel(_ model: String) throws(ProtocolError) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw invalid("A model name can't be empty") }
        guard !trimmed.hasPrefix("-") else { throw invalid("Model \"\(trimmed.prefix(32))\" can't start with -") }
        guard trimmed.utf8.count <= maxModelBytes, !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw invalid("Model \"\(trimmed.prefix(32))\" isn't a valid name")
        }
        return trimmed
    }

    /// `{pattern, label?, resolve?}` per pattern, each checked as `ConfigLoader` does (ICU compiles it, `(?<id>…)` group);
    /// an existing entry with the same pattern keeps its `label` and `resolve`.
    private static func references(_ patterns: [String], existing: [ReferenceConfig]) throws(ProtocolError) -> [ConfigFileEditor.JSONValue] {
        guard patterns.count <= ConfigLoader.maxReferences else { throw invalid("At most \(ConfigLoader.maxReferences) references") }
        var values: [ConfigFileEditor.JSONValue] = []
        for pattern in patterns {
            guard !pattern.isEmpty, (try? NSRegularExpression(pattern: pattern)) != nil else { throw invalid("Invalid pattern \"\(pattern)\"") }
            guard pattern.contains("(?<id>") else { throw invalid("Pattern \"\(pattern)\" needs an (?<id>…) group") }
            var members: [(String, ConfigFileEditor.JSONValue)] = [("pattern", .string(pattern))]
            if let kept = existing.first(where: { $0.pattern == pattern }) {
                if let label = kept.label { members.append(("label", .string(label))) }
                if let resolve = kept.resolve { members.append(("resolve", .array(resolve.map { .string($0) }))) }
            }
            values.append(.object(members))
        }
        return values
    }
}
