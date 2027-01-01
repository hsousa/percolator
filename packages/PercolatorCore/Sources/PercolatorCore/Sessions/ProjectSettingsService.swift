import Foundation
import PercolatorProtocol

/// Computes `Project.settings` (every layer of each `ProjectSettingKey`, #248) and keeps it in `StateStore`, which holds
/// it in memory only. Refreshes of one project run one at a time, in call order, so a slower older read can't overwrite a
/// newer one, and each remembers the project's `ResolvedConfig` so a refresh can tell what the agents resolved to before.
actor ProjectSettingsService {
    private let configs: ProjectConfigs
    private let store: StateStore
    /// The config of each project's last refresh (`lastConfig`).
    private var configsByProject: [ProjectID: ResolvedConfig] = [:]
    /// The last refresh queued per project; the next one waits for it.
    private var tails: [ProjectID: Task<RefreshResult, Never>] = [:]

    struct RefreshResult: Sendable {
        /// `Project.settings` changed (and was published).
        var changed: Bool
        /// The config of the refresh before this one; nil for the first refresh of the project or an unknown project.
        var previous: ResolvedConfig?
        /// `update`'s save failed.
        var error: (any Error)?
    }

    /// The resolved icon image per project, for `ProjectConfigWatcher`'s filter (#133).
    nonisolated let iconPaths: IconWatchPaths
    /// Where config issues go (once per change of a project's or the global config's set).
    nonisolated let issueLog: ConfigIssueLog

    init(configs: ProjectConfigs, store: StateStore, iconPaths: IconWatchPaths = IconWatchPaths(), issueLog: ConfigIssueLog = ConfigIssueLog()) {
        self.issueLog = issueLog
        self.configs = configs
        self.store = store
        self.iconPaths = iconPaths
    }

    /// The settings of a project not stored yet (`project.add`), remembering its config as the project's first refresh
    /// would, so the add reads the files once. `forget` drops it when the store kept another project instead.
    func computeForNewProject(_ project: Project) async -> ProjectSettings {
        let resolved = await resolve(project)
        configsByProject[project.id] = resolved.config
        return resolved.settings
    }

    func forget(_ id: ProjectID) {
        configsByProject[id] = nil
        issueLog.forget(Self.logSource(id))
        iconPaths.forget(id)
    }

    /// Recomputes the project's settings and stores them (`StateStore.setSettings` publishes only a change). True when
    /// they changed. An unknown project is false.
    @discardableResult
    func refresh(_ id: ProjectID) async -> Bool {
        await refreshReportingPrevious(id).changed
    }

    /// Like `refresh`, also answering the config the previous refresh saw (for a reconcile of the project's agents after
    /// a change nobody requested, e.g. an edit of a config file).
    func refreshReportingPrevious(_ id: ProjectID) async -> RefreshResult {
        await enqueue(id, mutate: nil)
    }

    /// Applies `mutate` (nil: none) to the stored project and stores the settings computed for the result in one
    /// `StateStore` update, so one `project.upserted` carries both (none when nothing changed). Serialized with the
    /// project's refreshes. Throws the save's error; the project and its settings are then left as they were. `previous`
    /// is the config of the refresh before this one, so a reconcile from it after a refresh that already reconciled
    /// (the watcher's, between the caller's write and this update) is a no-op.
    @discardableResult
    func update(_ id: ProjectID, _ mutate: (@Sendable (inout Project) -> Void)?) async throws -> RefreshResult {
        let result = await enqueue(id, mutate: mutate)
        if let error = result.error { throw error }
        return result
    }

    /// The config the project's last refresh read; nil before its first.
    func lastConfig(_ id: ProjectID) -> ResolvedConfig? { configsByProject[id] }

    /// The projects whose last config is remembered, for tests.
    var rememberedProjects: Set<ProjectID> { Set(configsByProject.keys) }

    /// Reads of the files (`resolve`), for tests.
    private(set) var resolveCount = 0

    private func enqueue(_ id: ProjectID, mutate: (@Sendable (inout Project) -> Void)?) async -> RefreshResult {
        let before = tails[id]
        let task = Task { () -> RefreshResult in
            _ = await before?.value
            return await performRefresh(id, mutate: mutate)
        }
        tails[id] = task
        let result = await task.value
        if tails[id] == task { tails[id] = nil }
        return result
    }

    private func performRefresh(_ id: ProjectID, mutate: (@Sendable (inout Project) -> Void)?) async -> RefreshResult {
        guard var project = await store.project(id) else {
            configsByProject[id] = nil
            return RefreshResult(changed: false)
        }
        mutate?(&project)
        let resolved = await resolve(project)
        let previous = configsByProject[id]
        guard let mutate else {
            configsByProject[id] = resolved.config
            let changed = await store.setSettings(id, resolved.settings)
            return RefreshResult(changed: changed, previous: previous)
        }
        do {
            let changed = try await store.updateProject(id, settings: resolved.settings, mutate)
            configsByProject[id] = resolved.config
            return RefreshResult(changed: changed, previous: previous)
        } catch {
            return RefreshResult(changed: false, previous: previous, error: error)
        }
    }

    private func resolve(_ project: Project) async -> (settings: ProjectSettings, config: ResolvedConfig) {
        resolveCount += 1
        let read = await configs.layers(for: project)
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        var fallback = project.userSettings ?? ProjectUserSettings()
        var issues: [ConfigIssue] = []
        fallback.icon = ConfigLoader.validatedIcon(fallback.icon, repositoryRoot: root, file: ConfigLoader.userSettingsSource, issues: &issues)
        var entries: [ProjectSettingKey: ProjectSettingEntry] = [:]
        // The worktree pool's keys (#750) and the default workspace (#874) exist only in git projects.
        for key in ProjectSettingKey.allCases where project.isGitRepository || !key.isGitOnly {
            // The local file wins over the fallback (`userSettings`); outside git only the latter exists.
            let local = project.isGitRepository ? read.layers.local?.settingValue(key) : nil
            var user = Self.normalized(local ?? fallback[key], key)
            let shared = project.isGitRepository ? Self.normalized(read.layers.shared?.settingValue(key), key) : nil
            // Only `agent.permissionMode` and the worktree commands are gated among the settings; the rest apply untrusted.
            // How work lands never applies from the repository's files here: the target branch's do (ADR 0063).
            let gated = key.isTrustGated
            let applied = shared == nil || !key.isLandingKey && (!gated || read.trust.shared.honoured)
            // A tracked local file is gated with `.percolator.json`, an untracked one by its own pin (#517); the fallback,
            // when it's the source, always applies.
            let localGate = read.localTracked ? read.trust.shared : read.trust.local
            var userApplied = local == nil || !(key.isLandingKey && read.localTracked) && (!gated || localGate.honoured)
            // A stripped local value lets the fallback apply (the merge's next layer): that's the User value shown.
            if !userApplied, let value = fallback[key] {
                user = Self.normalized(value, key)
                userApplied = true
            }
            var inherited = Self.normalized(read.layers.global?.settingValue(key), key)
            if key == .tint, inherited == nil { inherited = .string(TintHex.builtInDefault) }
            if inherited == nil { inherited = Self.builtInDefault(key) }
            let entry = ProjectSettingEntry(
                user: user, userApplied: userApplied, shared: shared, sharedApplied: applied, inherited: inherited)
            if entry != ProjectSettingEntry() { entries[key] = entry }
        }
        var settings = ProjectSettings(entries: entries, sharedAvailable: project.isGitRepository, localFileTracked: read.localTracked, panels: Self.panels(read, of: project),
            isConfigured: Self.isConfigured(read.layers, of: project))
        let icon = resolvedIcon(entries[.icon], project: project, root: root)
        settings.resolvedIcon = icon.resolved
        if case .image(let path, _)? = icon.resolved {
            iconPaths.set(project.id, path: path, root: root)
        } else if entries[.icon]?.layered == nil, let detected = project.detected?.icon {
            // Its file is gone (another branch): back with the file.
            iconPaths.set(project.id, path: detected.path, root: root)
        } else {
            iconPaths.set(project.id, path: nil, root: root)
        }
        // The global config's own issues are the same for every project: logged once, under its own source.
        let global = read.layers.globalIssues
        issueLog.report(global, source: ConfigIssueLog.globalSource)
        logIfChanged(read.issues.filter { !global.contains($0) } + issues + icon.issues, project: project)
        return (settings, read.config)
    }

    /// `ProjectSettings.isConfigured` (#1383): whether the project's files, or its record here, hold any value besides its look.
    /// Keys no client shows count too, and so do values waiting for trust; an empty table or the file's `version` says nothing.
    static func isConfigured(_ layers: ConfigLoader.ConfigLayers, of project: Project) -> Bool {
        let files = project.isGitRepository ? [layers.shared, layers.local].compactMap(\.self) : []
        return files.contains { holdsValue($0, besides: ["appearance", "version"]) }
            || project.userSettings.map { holdsValue($0, besides: ["tint", "icon"]) } == true
    }

    private static func holdsValue(_ value: some Encodable, besides ignored: Set<String>) -> Bool {
        func holds(_ json: Any) -> Bool {
            guard let table = json as? [String: Any] else { return !(json is NSNull) }
            return table.values.contains(where: holds)
        }
        guard let data = try? JSONEncoder().encode(value), let table = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return table.contains { !ignored.contains($0.key) && holds($0.value) }
    }

    /// `ProjectSettings.panels` (ADR 0058): each panel's User and Shared settings, with whether their props apply. The User
    /// side is the local file's over `userSettings`' (outside git only the latter); props the local file waits to have
    /// approved leave the fallback's showing when it has some, like any other setting.
    static func panels(_ read: ProjectConfigs.Read, of project: Project) -> [String: PanelSettingLayers]? {
        let fallback = project.userSettings?.panels ?? [:]
        let local = project.isGitRepository ? read.layers.local?.panels?.byName ?? [:] : [:]
        let shared = project.isGitRepository ? read.layers.shared?.panels?.byName ?? [:] : [:]
        let localHonoured = (read.localTracked ? read.trust.shared : read.trust.local).honoured
        func shown(_ settings: PanelSettings?) -> PanelSettings? {
            guard var settings, !settings.isEmpty else { return nil }
            // As the timer runs it (`PanelOverrideSet.interval`).
            let range = HostSettingsService.panelEveryRange
            settings.every = settings.every.map { min(max($0, range.lowerBound), range.upperBound) }
            return settings
        }
        var panels: [String: PanelSettingLayers] = [:]
        for name in Set(fallback.keys).union(local.keys).union(shared.keys) {
            var user = (fallback[name] ?? PanelSettings()).merging(local[name] ?? PanelSettings())
            var userApplied = localHonoured || (local[name]?.props ?? [:]).isEmpty
            if !userApplied, let own = fallback[name]?.props, !own.isEmpty {
                user.props = own
                userApplied = true
            }
            let layers = PanelSettingLayers(
                user: shown(user), userApplied: userApplied, shared: shown(shared[name]),
                sharedApplied: read.trust.shared.honoured || (shared[name]?.props ?? [:]).isEmpty)
            if !layers.isEmpty { panels[name] = layers }
        }
        return panels.isEmpty ? nil : panels
    }

    /// The icon in force (User, else Shared when applied, else the detected one (#902), else global), resolved against the project root.
    private func resolvedIcon(
        _ entry: ProjectSettingEntry?, project: Project, root: URL
    ) -> (resolved: ResolvedProjectIcon?, issues: [ConfigIssue]) {
        if let layered = entry?.layered { return IconResolver().resolve(layered.iconValue, root: root) }
        if let detected = IconResolver().resolve(detected: project.detected?.icon, root: root) { return (detected, []) }
        return IconResolver().resolve(entry?.inherited?.iconValue, root: root)
    }

    /// Config problems have no client channel; they go to the log (`ConfigIssueLog`), once per change.
    private func logIfChanged(_ issues: [ConfigIssue], project: Project) {
        issueLog.report(issues, source: Self.logSource(project.id), context: project.path)
    }

    private static func logSource(_ id: ProjectID) -> String { "project \(id)" }

    /// Logs the global config's own issues (`refreshAllSettings` at daemon start, so they show with no project too).
    func logGlobalIssues() {
        issueLog.report(configs.loader.readLayers(repositoryRoot: nil).globalIssues, source: ConfigIssueLog.globalSource)
    }

    /// The pool's built-in values (`ResolvedWorktreeReuse`, #750) and the built-in default workspace
    /// (`ResolvedConfig.defaultWorkspace`, #874), shown as inherited like the built-in tint.
    private static func builtInDefault(_ key: ProjectSettingKey) -> ProjectSettingValue? {
        switch key {
        case .defaultWorkspace: .string(ResolvedConfig.builtInDefaultWorkspace.rawValue)
        case .reuseWorktrees: .bool(true)
        case .poolMaxFree: .int(ResolvedWorktreeReuse.defaultMaxFree)
        case .poolIdleDays: .int(ResolvedWorktreeReuse.defaultIdleDays)
        case .poolWipe: .strings([])
        case .autoCompactAfter: .int(ResolvedConfig.defaultAutoCompactAfter)
        case .idleCompaction: .bool(ResolvedConfig.defaultIdleCompaction)
        case .autoResumeOnLimit: .bool(ResolvedConfig.defaultAutoResumeOnLimit)
        case .setupWait: .bool(false)
        case .mergeQueueUpdatesFolder: .bool(true)
        case .muteSimulatorsDuringTests: .bool(ResolvedConfig.defaultSimulatorsMuteDuringTests)
        case .issuePrompt: .string(IssuePrompt.defaultTemplate)
        case .landingWhen: .string(LandingMoment.asked.rawValue)
        case .setupCopy, .setupLink: .strings([])
        case .disposable: .disposableRules([])
        default: nil
        }
    }

    /// Tints as `#RRGGBB` uppercased; a tint that isn't one reads as unset (the merged config ignores nothing, but the
    /// clients can't show it).
    /// Pool values as `ResolvedWorktreeReuse` applies them (#750: a hand-edited `maxFree: -2` shows 0, blank wipe
    /// patterns are dropped), so Settings shows what the pool does. Setup lists and commands as `ResolvedWorktreeSetup`
    /// applies them (#1375: trimmed entries, blanks unset).
    private static func normalized(_ value: ProjectSettingValue?, _ key: ProjectSettingKey) -> ProjectSettingValue? {
        switch key {
        case .tint: value?.stringValue.flatMap(TintHex.normalized).map { .string($0) }
        case .poolMaxFree: value?.intValue.map { .int(max($0, 0)) }
        case .poolIdleDays: value?.intValue.map { .int(max($0, 1)) }
        case .autoCompactAfter: value?.intValue.map { .int(ResolvedConfig.clampedAutoCompactAfter($0)) }
        case .poolWipe: value?.stringsValue.map { .strings($0.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) }
        case .setupCopy, .setupLink: value?.stringsValue.map { .strings(ResolvedWorktreeSetup.entries($0)) }
        case .setupCommand, .teardownCommand, .mergeQueueVerify, .mergeQueueLanded: value?.stringValue.flatMap(ResolvedWorktreeSetup.command).map { .string($0) }
        case .landingMethod: value?.stringValue.flatMap(LandingMethod.init(setting:)).map { .string($0.rawValue) }
        case .landingWhen: value?.stringValue.flatMap(LandingMoment.init(setting:)).map { .string($0.rawValue) }
        default: value
        }
    }
}

extension PercolatorConfig {
    /// This layer's value of one project setting.
    func settingValue(_ key: ProjectSettingKey) -> ProjectSettingValue? {
        switch key {
        case .tint: appearance?.tint.map { .string($0) }
        case .icon: appearance?.icon.map { .icon($0) }
        case .model: agent?.model.map { .string($0) }
        case .effort: agent?.effort.map { .string($0) }
        case .permissionMode: agent?.permissionMode.map { .string($0) }
        case .imageSize: attachments?.imageSize.map { .string($0) }
        case .reuseWorktrees: worktrees?.reuse?.enabled.map { .bool($0) }
        case .poolMaxFree: worktrees?.reuse?.maxFree.map { .int($0) }
        case .poolIdleDays: worktrees?.reuse?.idleDays.map { .int($0) }
        case .poolWipe: worktrees?.reuse?.wipe.map { .strings($0) }
        case .defaultWorkspace: sessions?.defaultWorkspace.map { .string($0.rawValue) }
        case .autoCompactAfter: agent?.autoCompactAfter.map { .int($0) }
        case .idleCompaction: agent?.idleCompaction.map { .bool($0) }
        case .autoResumeOnLimit: agent?.autoResumeOnLimit.map { .bool($0) }
        case .setupCommand: worktrees?.setup?.command.map { .string($0) }
        case .setupWait: worktrees?.setup?.wait.map { .bool($0) }
        case .setupCopy: worktrees?.setup?.copy.map { .strings($0) }
        case .setupLink: worktrees?.setup?.link.map { .strings($0) }
        case .teardownCommand: worktrees?.teardown?.command.map { .string($0) }
        case .mergeQueueVerify: mergeQueue?.verify.map { .string($0) }
        case .mergeQueueLanded: mergeQueue?.landed.map { .string($0) }
        case .mergeQueueUpdatesFolder: mergeQueue?.updateProjectFolder.map { .bool($0) }
        case .landingMethod: landing?.method.map { .string($0) }
        case .landingWhen: landing?.when.map { .string($0) }
        case .issuePrompt: sessions?.issuePrompt.map { .string($0) }
        case .disposable: disk?.disposable.map { .disposableRules($0) }
        case .muteSimulatorsDuringTests: simulators?.muteDuringTests.map { .bool($0) }
        }
    }
}

extension ProjectSettingKey {
    /// The settings a repo layer sets only while its trust gate is honoured (`PercolatorConfig.removingTrustedOnlyKeys`).
    var isTrustGated: Bool { self == .permissionMode || isCommand || isLandingChoice }
}
