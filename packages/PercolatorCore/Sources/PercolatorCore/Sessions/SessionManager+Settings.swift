import Foundation
import PercolatorProtocol
import os

/// `project.updateSetting` (#248): writes one setting to the User (`.percolator.local.json`, or `Project.userSettings`
/// outside git) and/or Shared (`.percolator.json`) layer, then refreshes `Project.settings` and reconciles agents.
extension SessionManager {
    /// A change to the stored project, applied with the settings computed for it (`ProjectSettingsService.update`).
    typealias ProjectMutation = @Sendable (inout Project) -> Void

    /// Validates every `.set` first (nothing is written when one fails), then writes Shared before User. A failure after
    /// the Shared write still refreshes the settings (they show both files' true state) and reconciles, then throws.
    /// Writing a trust-gated setting (`agent.permissionMode`, a worktree command, #1375) to a gated file
    /// (`.percolator.json`, a tracked local file) re-pins the trust hash only when that gate was honoured before and
    /// nothing else gated changed (`repinAllowed`); writing one (or flushing a mode) into an untracked local file re-pins
    /// `trustedLocalHash` the same way (`localRepinAllowed`, #517).
    /// Publishes at most one `project.upserted`, carrying the final settings. `approvesTrust` false (an agent's write,
    /// #1382): no pin follows, so a gated value it wrote stays withheld until the person trusts it.
    public func updateProjectSetting(_ params: UpdateProjectSettingParams, approvesTrust: Bool = true) async throws -> Project {
        try await inFileOrder(params.projectID) { try await $0.writeProjectSetting(params, approvesTrust: approvesTrust) }
    }

    private func writeProjectSetting(_ params: UpdateProjectSettingParams, approvesTrust: Bool) async throws -> Project {
        guard let before = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        guard params.user != nil || params.shared != nil else {
            throw ProtocolError(code: .invalidRequest, message: "Nothing to change for \(params.key.rawValue)")
        }
        if params.shared != nil, !before.isGitRepository {
            throw ProtocolError(code: .invalidRequest, message: "\(before.name) isn't a git repository, so it has no shared settings")
        }
        if let reason = Self.gitOnlyRefusal(params.key, project: before.name), !before.isGitRepository {
            throw ProtocolError(code: .invalidRequest, message: reason)
        }
        let user = try await validated(params.user, key: params.key, project: before)
        let shared = try await validated(params.shared, key: params.key, project: before)

        let snapshot = await configs.layers(for: before)
        let sessions = await store.sessions(in: params.projectID)

        var failure: (any Error)?
        var writes = LayerWrites()
        do {
            writes = try await writeLayers(
                user: user, shared: shared, key: params.key, project: before,
                keepsModeOut: snapshot.localTracked || !snapshot.trust.local.honoured)
        } catch {
            failure = error
        }
        var mutation = writes.mutation
        // The files of the shared gate this request wrote: `.percolator.json`, and a local file git tracks.
        var gatedFiles: Set<String> = []
        if shared != nil { gatedFiles.insert(ConfigLoader.repositoryFileName) }
        if user != nil, before.isGitRepository, snapshot.localTracked { gatedFiles.insert(ConfigLoader.localFileName) }
        // A value some layer holds unapproved (a scope move of a withheld command) is never approved by writing it again.
        // Not for how work lands: a repository's value there waits for its branch, not for trust, and a pick names all there is to it.
        let approved = await approvedQueueCommand(params.key, in: params.projectID)
        let copiesWithheld = !params.key.isLandingChoice
            && Self.copiesWithheld(user: user, shared: shared, entry: before.settings?[params.key], approved: approved)
        if approvesTrust, params.key.isTrustGated, !copiesWithheld, !gatedFiles.isEmpty, snapshot.trust.shared.honoured {
            let after = await configs.layers(for: before).trust.shared
            if Self.repinAllowed(before: snapshot.trust.shared.items, after: after.items, writtenFiles: gatedFiles, key: params.key) {
                let hash = after.hash
                mutation = Self.combine(mutation) { $0.trustedConfigHash = hash }
            }
        }
        // An untracked local file the daemon wrote a mode into: its own pin follows when nothing else changed (#517).
        if approvesTrust, user != nil, !writes.gated.isEmpty, !copiesWithheld, let repin = await localRepin(before, before: snapshot, wrote: writes.gated) {
            mutation = Self.combine(mutation, repin)
        }
        // One `project.upserted` with the stored changes and the settings computed for them.
        // Reconciled from the config the refresh before this one recorded: a refresh after the write (the watcher's)
        // already reconciled from the snapshot, so this one is then a no-op.
        let previous: ResolvedConfig?
        do {
            previous = try await projectSettings.update(params.projectID, mutation).previous
        } catch {
            previous = await projectSettings.refreshReportingPrevious(params.projectID).previous
            failure = failure ?? ProtocolError(code: .internalError, message: "Couldn't save the project's settings: \(error.localizedDescription)")
        }
        await reconcileAgents(previousConfig: previous ?? snapshot.config, sessions: sessions)
        await pruneIfPoolConfigChanged(params.projectID, previous: previous ?? snapshot.config)
        if params.key.isLandingKey { await mergeQueue?.configChanged(params.projectID) }
        if params.key == .icon, before.isGitRepository { await syncIconExclude(params.projectID) }
        if let failure { throw failure }
        guard let stored = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        return stored
    }

    /// `project.settings` (#1382): an agent's read, or write of `changes` into one layer (User, or Shared when `shared`), of
    /// the project `session` belongs to. Every change is validated before any is written; then each key goes through
    /// `updateProjectSetting` in key order. A gated key's set never approves a trust gate (an agent can't approve its own
    /// command); removing one may repin (it only narrows what runs). `agent.permissionMode` is refused here: the person's
    /// (`RequestHandler` checks the agent's own mode first).
    func agentProjectSettings(session: SessionID, changes: [ProjectSettingKey: SettingChange], shared: Bool) async throws -> Project {
        guard let caller = await store.session(session), let project = await store.project(caller.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(session)")
        }
        guard !changes.isEmpty else { return project }
        if changes[.permissionMode] != nil {
            throw ProtocolError(
                code: .personRequired,
                message: "\(ProjectSettingKey.permissionMode.rawValue) is the person's to change: ask them to set it in the project's Settings")
        }
        // How an agent's own work reaches the remote, and whether anybody is asked first (ADR 0065).
        if let key = changes.keys.filter(\.isLandingChoice).min(by: { $0.rawValue < $1.rawValue }) {
            throw ProtocolError(
                code: .personRequired, message: "\(key.rawValue) is the person's to change: ask them to set it in the project's Settings")
        }
        if shared, !project.isGitRepository {
            throw ProtocolError(code: .invalidRequest, message: "\(project.name) isn't a git repository, so it has no shared settings")
        }
        // Rules are judged by, and written after, the lists this same call leaves (#1734).
        let needs = changes[.disposable] == nil ? nil : await neededPaths(after: changes, shared: shared, project: project)
        var validatedChanges: [(ProjectSettingKey, SettingChange)] = []
        for key in changes.keys.sorted(by: { ($0 == .disposable ? 1 : 0, $0.rawValue) < ($1 == .disposable ? 1 : 0, $1.rawValue) }) {
            if !project.isGitRepository, let reason = Self.gitOnlyRefusal(key, project: project.name) {
                throw ProtocolError(code: .invalidRequest, message: reason)
            }
            guard let change = try await validated(changes[key], key: key, project: project, needs: needs) else { continue }
            validatedChanges.append((key, change))
        }
        // It is what stands between a branch and the remote: taking it out would land unchecked work (#1591). Validated first:
        // a blank command is a removal too.
        if changes[.mergeQueueVerify] == .remove || validatedChanges.contains(where: { $0.0 == .mergeQueueVerify && $0.1 == .remove }) {
            throw ProtocolError(
                code: .personRequired,
                message: "Removing \(ProjectSettingKey.mergeQueueVerify.rawValue) is the person's to do: ask them to do it in the project's Settings")
        }
        let snapshot = await configs.layers(for: project)
        for (key, change) in validatedChanges {
            if let reason = Self.agentGatedRefusal(key, change, shared: shared, project: project, snapshot: snapshot) {
                throw ProtocolError(code: .personRequired, message: reason)
            }
        }
        // Each key is its own write: with both changing, no rules apply until the lists are in place, so neither a sweep in
        // between nor a write that fails leaves rules deleting what the old settings and the new ones both keep (#1734).
        if changes[.disposable] != nil, changes[.setupCopy] != nil || changes[.setupLink] != nil {
            validatedChanges.insert((.disposable, .set(.disposableRules([]))), at: 0)
        }
        var updated = project
        for (key, change) in validatedChanges {
            let params = UpdateProjectSettingParams(
                projectID: project.id, key: key, user: shared ? nil : change, shared: shared ? change : nil)
            updated = try await updateProjectSetting(params, approvesTrust: !key.isTrustGated || change == .remove)
        }
        return updated
    }

    /// What the project needs once `changes` are written to one layer (#1734).
    private func neededPaths(after changes: [ProjectSettingKey: SettingChange], shared: Bool, project: Project) async -> NeededPaths {
        let layers = await configs.layers(for: project).layers
        func list(_ key: ProjectSettingKey) -> [String] {
            func value(_ layer: PercolatorConfig?, changed: Bool) -> [String]? {
                switch changes[key] {
                case .set(let value)? where changed: value.stringsValue
                case .remove? where changed: nil
                default: layer?.settingValue(key)?.stringsValue
                }
            }
            return ResolvedWorktreeSetup.entries(
                value(layers.local, changed: !shared) ?? value(layers.shared, changed: shared) ?? value(layers.global, changed: false) ?? [])
        }
        return NeededPaths(copy: list(.setupCopy), link: list(.setupLink))
    }

    /// Why an agent may not set gated `key` (#1382): each file's approval is one hash, so a new unapproved value would
    /// withhold everything the person trusted under the same gate (their `agent.permissionMode` too, which may loosen running
    /// agents). Refused while that gate is honoured and holds any other item, or (User layer) while a fallback mode waits in
    /// `Project.userSettings` to be flushed into the file. Nil when nothing the person approved can stop applying: a
    /// removal, an unchanged value, a gate already withheld or empty.
    static func agentGatedRefusal(
        _ key: ProjectSettingKey, _ change: SettingChange, shared: Bool, project: Project, snapshot: ProjectConfigs.Read
    ) -> String? {
        guard key.isTrustGated, case .set(let value) = change else { return nil }
        // In the repository's files the queue's commands are in no gate (ADR 0063): the person approves them once landed.
        if key.isLandingKey, shared || snapshot.localTracked { return nil }
        let file = shared ? ConfigLoader.repositoryFileName : ConfigLoader.localFileName
        let gate = shared || snapshot.localTracked ? snapshot.trust.shared : snapshot.trust.local
        let written = gate.items.first { $0.file == file && $0.key == key.rawValue }
        if let written, written.value == value.stringValue { return nil }
        let others = gate.items.filter { !($0.file == file && $0.key == key.rawValue) }
        let fallbackMode = !shared && project.userSettings?.permissionMode != nil
        guard (gate.honoured && !others.isEmpty) || fallbackMode else { return nil }
        let trusted = fallbackMode ? ProjectSettingKey.permissionMode.rawValue
            : Array(Set(others.map(\.key))).sorted().joined(separator: ", ")
        return "Setting \(key.rawValue) in \(file) would pause what the person already trusted there (\(trusted)) until they trust "
            + "the file again: ask them to set it in the project's Settings"
    }

    /// Keeps `.git/info/exclude` in step with the icon: a User-layer `.image(".percolator/icon.*")` (an imported, personal
    /// icon) is excluded (probing that file); else the entry is dropped only when the Shared layer names a
    /// `.percolator/icon.*` (that file must be committable) or no icon file is left in `.percolator/`; otherwise it stays,
    /// so a private file left behind by Reset or a symbol never shows up as committable. Failures are logged.
    private func syncIconExclude(_ id: ProjectID) async {
        guard let project = await store.project(id) else { return }
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        func importedPath(_ value: ProjectSettingValue?) -> String? {
            let prefix = IconImageStore.directoryName + "/"
            guard case .icon(.image(let path))? = value, path.hasPrefix(prefix),
                  IconImageStore.isIconName(String(path.dropFirst(prefix.count))) else { return nil }
            return path
        }
        let entry = project.settings?[.icon]
        let directory = root.appending(path: IconImageStore.directoryName).path
        let iconLeft = await BlockingIO.runToCompletion {
            ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).contains(where: IconImageStore.isIconName)
        }
        do {
            if let path = importedPath(entry?.user) {
                try await GitExclude.ensureIconExcluded(root: root, path: path)
            } else if importedPath(entry?.shared) != nil || !iconLeft {
                try await GitExclude.removeIconExclude(root: root)
            }
        } catch {
            Self.logger.warning("Couldn't update the icon exclude in \(project.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// Recomputes every project's settings (daemon start, before serving).
    func refreshAllSettings() async {
        // First, so the global config's issues are logged even with no project.
        await projectSettings.logGlobalIssues()
        for project in await store.projects {
            await adoptGitIfNeeded(project.id)
            await projectSettings.refresh(project.id)
            await refreshRemotes(project.id)
        }
    }

    // MARK: Config file watcher

    /// Watches every stored git project's config files (daemon start, before the first settings refresh, so no edit in
    /// between is missed); `addProject` adds later ones. A second call does nothing.
    func startConfigWatcher(watching: any FileWatching = FSEventsWatching()) async {
        guard configWatcher == nil else { return }
        let watcher = ProjectConfigWatcher(
            watching: watching, iconPaths: projectSettings.iconPaths, setupPaths: setupPaths,
            onIdentityChange: { [weak self] in await self?.followIdentity($0) },
            onChange: { [weak self] in await self?.configFilesChanged($0) })
        configWatcher = watcher
        for project in await store.projects { await watcher.watch(project) }
    }

    /// A project added before its folder became a git repository stays non-git forever otherwise: when `.git` now
    /// exists, flips the flag, swaps the watch to the repo config files and refreshes the settings (shared layer, git-only keys).
    func adoptGitIfNeeded(_ id: ProjectID) async {
        guard let project = await store.project(id), !project.isGitRepository, !removingProjects.contains(id) else { return }
        let url = URL(fileURLWithPath: project.path, isDirectory: true)
        guard await worktrees.isRepository(url) else { return }
        guard let adopted = try? await store.updateProject(id, { $0.isGitRepository = true }), adopted.isGitRepository else { return }
        await configWatcher?.unwatch(id)
        await configWatcher?.watch(adopted)
        await projectSettings.refresh(id)
        await refreshRemotes(id)
    }

    func stopConfigWatcher() async {
        guard let watcher = configWatcher else { return }
        configWatcher = nil
        await watcher.stopAll()
    }

    /// A config file of the project changed outside a request (editor, `git pull`, branch switch, or the daemon's own
    /// write, which then refreshes to no change): refresh, and reconcile its running agents when the settings moved.
    func configFilesChanged(_ id: ProjectID) async {
        guard !shuttingDown, await store.project(id) != nil else { return }
        await adoptGitIfNeeded(id)
        // `.git/config` (remotes) reports here too; reading them is one cheap git call.
        await refreshRemotes(id)
        let sessions = await store.sessions(in: id)
        let result = await projectSettings.refreshReportingPrevious(id)
        // Not waited for: it runs git, and agents mustn't wait for it (#1731).
        Task { await self.checkSetup(id) }
        // Not in `Project.settings`: compared on its own (#1322). Off this path: it runs xcslot per private simulator, and
        // agents mustn't wait for it (`SimulatorServicesSync.stop` refuses it once the daemon stops).
        if let previous = result.previous, let hook = simulatorServicesChanged, !shuttingDown {
            let now = await projectSettings.lastConfig(id)
            if previous.simulatorServices != now?.simulatorServices || previous.localSimulatorServices != now?.localSimulatorServices {
                Task { await hook(id) }
            }
        }
        // Trust may have moved without a setting changing.
        await mergeQueue?.configChanged(id)
        guard result.changed, let previous = result.previous else { return }
        await afterConfigRefresh?()
        // Shutdown may have begun while the refresh ran.
        guard !shuttingDown else { return }
        await reconcileAgents(previousConfig: previous, sessions: sessions)
        await pruneIfPoolConfigChanged(id, previous: previous)
    }

    // MARK: Validation

    /// Why a non-git project refuses `key`; nil for a key every project has (`ProjectSettingKey.isGitOnly` false).
    static func gitOnlyRefusal(_ key: ProjectSettingKey, project name: String) -> String? {
        switch key {
        case .reuseWorktrees, .poolMaxFree, .poolIdleDays, .poolWipe:
            "\(name) isn't a git repository, so it has no worktree pool"
        case .defaultWorkspace:
            "\(name) isn't a git repository, so its new sessions always use the project folder"
        case .autoCompactAfter, .idleCompaction:
            "\(name) isn't a git repository, so it has no project config to hold its compaction settings"
        case .autoResumeOnLimit:
            "\(name) isn't a git repository, so it has no project config to hold its resume setting"
        case .setupCommand, .setupWait, .setupCopy, .setupLink, .teardownCommand:
            "\(name) isn't a git repository, so it has no worktrees to set up"
        case .mergeQueueVerify, .mergeQueueLanded, .mergeQueueUpdatesFolder:
            "\(name) isn't a git repository, so it has no merge queue"
        case .landingMethod, .landingWhen:
            "\(name) isn't a git repository, so its work doesn't land anywhere"
        case .muteSimulatorsDuringTests:
            "\(name) isn't a git repository, so its sessions have no simulators of their own to mute"
        case .issuePrompt:
            "\(name) isn't a git repository, so it has no project config to hold its issue prompt"
        case .disposable:
            "\(name) isn't a git repository, and only files git ignores are ever cleaned up"
        case .tint, .icon, .model, .effort, .permissionMode, .imageSize:
            nil
        }
    }

    /// The change with its value normalized (tint uppercased), or the refusal. `needs`: what cleanup rules are judged by, nil = the
    /// project's lists now.
    private func validated(
        _ change: SettingChange?, key: ProjectSettingKey, project: Project, needs: NeededPaths? = nil
    ) async throws -> SettingChange? {
        guard case .set(let value) = change else { return change }
        func wrongKind() -> ProtocolError {
            ProtocolError(code: .invalidRequest, message: "\(key.rawValue) doesn't take that kind of value")
        }
        switch key {
        case .tint:
            guard let raw = value.stringValue else { throw wrongKind() }
            guard let tint = TintHex.normalized(raw) else {
                throw ProtocolError(code: .invalidTint, message: "A tint is #RRGGBB, not \(raw)")
            }
            return .set(.string(tint))
        case .icon:
            guard let icon = value.iconValue else { throw wrongKind() }
            try validate(icon, project: project)
            return change
        case .model, .effort, .permissionMode:
            guard let raw = value.stringValue else { throw wrongKind() }
            let settings = switch key {
            case .model: AgentSettings(model: raw)
            case .effort: AgentSettings(effort: raw)
            default: AgentSettings(permissionMode: raw)
            }
            // Checked against the provider the project's new sessions get.
            try await validateSettings(settings, provider: project.defaultProvider ?? .claude, project: project)
            return change
        case .imageSize:
            guard let raw = value.stringValue else { throw wrongKind() }
            guard ImageSizePreset(setting: raw) != nil else {
                let names = ImageSizePreset.allCases.map(\.rawValue).joined(separator: ", ")
                throw ProtocolError(code: .invalidRequest, message: "An image size is one of \(names), not \(raw)")
            }
            return change
        case .reuseWorktrees, .poolMaxFree, .poolIdleDays, .poolWipe:
            return .set(try WorktreePoolLimits.validated(value, key: key))
        case .autoCompactAfter:
            guard let tokens = value.intValue else { throw wrongKind() }
            guard AutoCompactRules.isValid(tokens) else {
                throw ProtocolError(
                    code: .invalidRequest,
                    message: "\(key.rawValue) is 0 (off) or \(AutoCompactRules.range.lowerBound)...\(AutoCompactRules.range.upperBound), not \(tokens)")
            }
            return change
        case .idleCompaction, .autoResumeOnLimit, .mergeQueueUpdatesFolder, .muteSimulatorsDuringTests:
            guard value.boolValue != nil else { throw wrongKind() }
            return change
        case .setupCommand, .teardownCommand, .mergeQueueVerify, .mergeQueueLanded:
            guard let command = value.stringValue else { throw wrongKind() }
            // A blank command is no command: removed, as `ResolvedWorktreeSetup` would ignore it.
            return ResolvedWorktreeSetup.command(command) == nil ? .remove : change
        case .issuePrompt:
            guard let text = value.stringValue else { throw wrongKind() }
            guard text.utf8.count <= IssuePrompt.maxTemplateBytes else {
                throw ProtocolError(code: .invalidRequest, message: "\(key.rawValue) is over \(IssuePrompt.maxTemplateBytes) bytes")
            }
            return IssuePrompt.template(text) == nil ? .remove : change
        case .setupWait:
            guard value.boolValue != nil else { throw wrongKind() }
            return change
        case .setupCopy, .setupLink:
            guard let list = value.stringsValue else { throw wrongKind() }
            let entries = ResolvedWorktreeSetup.entries(list)
            for entry in entries {
                if let reason = WorktreeSetupFiles.refusal(of: entry) {
                    throw ProtocolError(code: .invalidRequest, message: "\(entry) is \(reason)")
                }
            }
            return .set(.strings(entries))
        case .disposable:
            guard let rules = value.rulesValue else { throw wrongKind() }
            if let reason = DisposableRule.refusal(of: rules) {
                throw ProtocolError(code: .invalidRequest, message: "\(key.rawValue): \(reason)")
            }
            var needed = needs
            if needed == nil { needed = NeededPaths(await configs.config(for: project).worktreeSetup) }
            let path = project.path
            let caseInsensitive = await BlockingIO.runToCompletion { URL(fileURLWithPath: path, isDirectory: true).isOnCaseInsensitiveVolume }
            if let reason = needed?.refusal(of: rules, caseInsensitive: caseInsensitive) {
                throw ProtocolError(code: .invalidRequest, message: "\(key.rawValue): \(reason)")
            }
            return .set(.disposableRules(rules))
        case .landingMethod, .landingWhen:
            guard let raw = value.stringValue else { throw wrongKind() }
            let known = key == .landingMethod ? LandingMethod.allCases.map(\.rawValue) : LandingMoment.allCases.map(\.rawValue)
            guard known.contains(raw) else {
                throw ProtocolError(code: .invalidRequest, message: "\(key.rawValue) is one of \(known.joined(separator: ", ")), not \(raw)")
            }
            return change
        case .defaultWorkspace:
            guard let raw = value.stringValue else { throw wrongKind() }
            guard DefaultWorkspace(rawValue: raw) != nil else {
                let names = DefaultWorkspace.allCases.map(\.rawValue).joined(separator: ", ")
                throw ProtocolError(code: .invalidRequest, message: "A default workspace is one of \(names), not \(raw)")
            }
            return change
        }
    }

    private func validate(_ icon: ProjectIcon, project: Project) throws {
        switch icon {
        case .symbol(let name):
            guard IconSymbolRule.isValid(name) else {
                throw ProtocolError(code: .invalidRequest, message: "An icon symbol is a non-empty SF Symbol name of at most \(IconSymbolRule.maxBytes) bytes")
            }
        case .emoji(let emoji):
            guard EmojiRule.isValid(emoji) else { throw ProtocolError(code: .invalidRequest, message: "An emoji icon is exactly one emoji") }
        case .image:
            var issues: [ConfigIssue] = []
            let root = URL(fileURLWithPath: project.path, isDirectory: true)
            guard ConfigLoader.validatedIcon(icon, repositoryRoot: root, file: "", issues: &issues) != nil else {
                throw ProtocolError(code: .invalidRequest, message: issues.first?.message ?? "Invalid icon image")
            }
        }
    }

    // MARK: Writes

    /// Whether the trust may be re-pinned to `after` (the repo's gated items once the request wrote): only when they
    /// differ from `before` (what the trust was evaluated against) solely in `key` (a trust-gated setting:
    /// `agent.permissionMode` or a worktree command, #1375) of the files the request wrote. Anything else gated that
    /// changed in between (another edit of the repo) was never shown to the person, so the hash stays.
    static func repinAllowed(before: [TrustItem], after: [TrustItem], writtenFiles: Set<String>, key: ProjectSettingKey) -> Bool {
        func others(_ items: [TrustItem]) -> [TrustItem] {
            items.filter { !(writtenFiles.contains($0.file) && $0.key == key.rawValue) }
        }
        return others(before) == others(after)
    }

    /// Whether a write sets a trust-gated value that a layer of `entry` holds unapproved (#1375): moving a withheld command
    /// between scopes. Such a write never re-pins: the person approves it in the trust sheet like any other.
    /// `approved`: the text the person allowed on the merge queue's card, which is no longer withheld from anywhere.
    static func copiesWithheld(user: SettingChange?, shared: SettingChange?, entry: ProjectSettingEntry?, approved: String? = nil) -> Bool {
        guard let entry else { return false }
        let withheld = [entry.userApplied ? nil : entry.user, entry.sharedApplied ? nil : entry.shared].compactMap(\.self)
            .filter { approved == nil || $0.stringValue.flatMap(MergeQueueText.asShown) != approved }
        return [user, shared].contains { change in
            if case .set(let value)? = change { withheld.contains(value) } else { false }
        }
    }

    private func approvedQueueCommand(_ key: ProjectSettingKey, in id: ProjectID) async -> String? {
        guard key.isMergeQueueCommand, let consent = await store.mergeQueues[id]?.consent else { return nil }
        return key == .mergeQueueLanded ? consent.landed : consent.verify
    }

    /// Whether an untracked local file's pin may move to `after` (its gated items once the daemon wrote each `written`
    /// trust-gated setting's value; nil = removed): only when its items were honoured before the write and `after` is
    /// exactly `before` with those values. An edit nobody approved, before or racing the write, is never approved by it
    /// (#517).
    static func localRepinAllowed(
        before: [TrustItem], beforeHonoured: Bool, after: [TrustItem], wrote written: [(key: ProjectSettingKey, value: String?)]
    ) -> Bool {
        repinAllowedExactly(
            before: before, beforeHonoured: beforeHonoured, after: after,
            wrote: written.map { TrustWrite(file: ConfigLoader.localFileName, key: $0.key.rawValue, value: $0.value) })
    }

    /// A trust-gated item the daemon wrote; `value` nil = removed.
    struct TrustWrite: Equatable {
        var file: String
        var key: String
        var value: String?
    }

    /// Whether a gate's approval may move to `after`: it was honoured before the write and `after` is exactly `before` with
    /// each `written` item. An edit nobody approved, before or racing the write, is never approved by it.
    static func repinAllowedExactly(before: [TrustItem], beforeHonoured: Bool, after: [TrustItem], wrote written: [TrustWrite]) -> Bool {
        guard beforeHonoured else { return false }
        var expected = Set(before.filter { item in !written.contains { $0.file == item.file && $0.key == item.key } })
        for write in written {
            if let value = write.value { expected.insert(TrustItem(file: write.file, key: write.key, value: value)) }
        }
        return Set(after) == expected && after.count == expected.count
    }

    /// The local file's pin after the daemon wrote `written` (trust-gated settings and their values) into it, when
    /// `localRepinAllowed`; nil otherwise. Also for writers outside `updateProjectSetting` (migration flush, provider switch).
    func localRepin(
        _ project: Project, before: ProjectConfigs.Read, wrote written: [(key: ProjectSettingKey, value: String?)]
    ) async -> ProjectMutation? {
        guard project.isGitRepository, !before.localTracked else { return nil }
        let after = await configs.layers(for: project)
        guard !after.localTracked, Self.localRepinAllowed(
            before: before.trust.local.items, beforeHonoured: before.trust.local.honoured, after: after.trust.local.items,
            wrote: written
        ) else { return nil }
        let hash = after.trust.local.hash
        return { $0.trustedLocalHash = hash }
    }

    static func combine(_ first: ProjectMutation?, _ second: @escaping ProjectMutation) -> ProjectMutation {
        guard let first else { return second }
        return { project in
            first(&project)
            second(&project)
        }
    }

    /// Writes the files (git) and answers the change the stored project still needs (`userSettings`; nil: none), which
    /// the caller applies together with the settings. A User write in git moves the migration fallback into the local
    /// file: the fallback is read from the store right before the file writes (no suspension in between), and the
    /// answered change clears only the keys still holding the values flushed (compare-and-clear), so a fallback edited
    /// meanwhile is neither resurrected nor lost. With `keepsModeOut` (a tracked local file, or an untracked one whose
    /// gated items aren't honoured) `agent.permissionMode` isn't flushed: it would be gated there.
    func writeLayers(
        user: SettingChange?, shared: SettingChange?, key: ProjectSettingKey, project: Project, keepsModeOut: Bool
    ) async throws -> LayerWrites {
        guard project.isGitRepository else {
            guard let user else { return LayerWrites() }
            let value = Self.value(of: user)
            return LayerWrites(mutation: { project in
                var settings = project.userSettings ?? ProjectUserSettings()
                settings[key] = value
                project.userSettings = settings.isEmpty ? nil : settings
            })
        }
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        if let shared {
            try Self.apply(shared, key: key, to: root.appending(path: ConfigLoader.repositoryFileName))
        }
        guard let user else { return LayerWrites() }
        // A removal with no fallback to flush writes nothing new: `.git/info/exclude` is left alone.
        let pending = await store.project(project.id)?.userSettings ?? ProjectUserSettings()
        let excludes = Self.value(of: user) != nil || !pending.isEmpty
        if excludes {
            do {
                try await GitExclude.ensureLocalFileExcluded(root: root)
            } catch {
                Self.logger.warning("Couldn't exclude \(ConfigLoader.localFileName, privacy: .public) in \(project.path, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        let local = root.appending(path: ConfigLoader.localFileName)
        // From here to the last write: no suspension, so the fallback read is the one flushed. Without the exclude step
        // (a removal) a fallback set meanwhile isn't flushed: it stays in `userSettings`.
        let fallback: ProjectUserSettings = if excludes {
            await store.project(project.id)?.userSettings ?? ProjectUserSettings()
        } else {
            ProjectUserSettings()
        }
        // A gated key the local file would gate (an unapproved item, the trust `changed`) stays in the fallback.
        var flush = LocalFlush()
        if !fallback.isEmpty {
            // Each key the file doesn't set (the one being written aside) moves into it.
            try flushToLocalFile(fallback, root: root, except: key, keepsModeOut: keepsModeOut, into: &flush)
        }
        try Self.apply(user, key: key, to: local)
        var writes = LayerWrites()
        if key.isTrustGated { writes.gated.append((key, Self.value(of: user)?.stringValue)) }
        if key != .permissionMode, flush.written.contains(.permissionMode) {
            writes.gated.append((.permissionMode, fallback.permissionMode))
        }
        guard !fallback.isEmpty else { return writes }
        writes.mutation = { [kept = flush.kept] project in
            guard var current = project.userSettings else { return }
            for other in ProjectSettingKey.allCases where !kept.contains(other) && current[other] == fallback[other] {
                current[other] = nil
            }
            project.userSettings = current.isEmpty ? nil : current
        }
        return writes
    }

    /// What `writeLayers` did: the change the stored project still needs, and the trust-gated settings it wrote into the
    /// local file (`value` nil = removed): the written key, and a mode the flush moved there.
    struct LayerWrites {
        var mutation: ProjectMutation?
        var gated: [(key: ProjectSettingKey, value: String?)] = []
    }

    /// What `flushToLocalFile` did: the keys it wrote to the local file, and the keys it left out because the local
    /// file would gate them.
    struct LocalFlush {
        var written: Set<ProjectSettingKey> = []
        var kept: Set<ProjectSettingKey> = []
    }

    /// Writes each key of `values` that `.percolator.local.json` doesn't set (read now; `skip` aside) into it. With
    /// `keepsModeOut` (a tracked local file, or an untracked one whose gated items aren't honoured) `agent.permissionMode`
    /// isn't written (it would be gated there) but recorded in `kept`. `flush` records each key as it is written, so after
    /// a throw the caller knows what reached the file. No suspension. Shared by a User write's flush of the migration
    /// fallback and the startup migration.
    func flushToLocalFile(
        _ values: ProjectUserSettings, root: URL, except skip: ProjectSettingKey? = nil, keepsModeOut: Bool, into flush: inout LocalFlush
    ) throws {
        let local = root.appending(path: ConfigLoader.localFileName)
        try Self.checkWritable(local)
        let file = configs.loader.readLayers(repositoryRoot: root).local
        for key in ProjectSettingKey.allCases where key != skip && file?.settingValue(key) == nil {
            guard let value = values[key] else { continue }
            if keepsModeOut, key == .permissionMode {
                flush.kept.insert(key)
                continue
            }
            try beforeLocalWrite?(key)
            try Self.apply(.set(value), key: key, to: local)
            flush.written.insert(key)
        }
    }

    private static func value(of change: SettingChange) -> ProjectSettingValue? {
        if case .set(let value) = change { value } else { nil }
    }

    static func apply(_ change: SettingChange, key: ProjectSettingKey, to file: URL) throws {
        let json: ConfigFileEditor.JSONValue? = switch value(of: change) {
        case .string(let string)?: .string(string)
        case .icon(.symbol(let name))?: .object([("symbol", .string(name))])
        case .icon(.emoji(let emoji))?: .object([("emoji", .string(emoji))])
        case .icon(.image(let path))?: .object([("image", .string(path))])
        case .bool(let flag)?: .bool(flag)
        case .int(let number)?: .int(number)
        case .strings(let list)?: .array(list.map { .string($0) })
        case .rules(let rules)?: .array(rules.map(Self.json))
        case nil: nil
        }
        let keyPath = key.rawValue.split(separator: ".").map(String.init)
        do {
            try ConfigFileEditor.apply(file: file) { text in
                guard key.isWorktreePoolKey else { return [(keyPath, json)] }
                return WorktreePoolLimits.edits(keyPath: keyPath, value: json, in: text)
            }
        } catch {
            throw protocolError(error, file: file)
        }
    }

    private static func json(_ rule: DisposableRule) -> ConfigFileEditor.JSONValue {
        let keep = rule.keep.map { [("keep", ConfigFileEditor.JSONValue.int($0))] } ?? []
        let age = rule.olderThanDays.map { [("olderThanDays", ConfigFileEditor.JSONValue.int($0))] } ?? []
        return .object([("glob", .string(rule.glob))] + keep + age)
    }

    /// Refuses a config file the daemon won't write (a symbolic link, dangling or not, or not a regular file) even when
    /// no key needs writing, so a flush never counts a linked file's values as already there.
    static func checkWritable(_ file: URL) throws {
        do {
            _ = try ConfigFileEditor.regularFileExists(file, name: file.lastPathComponent)
        } catch {
            throw protocolError(error, file: file)
        }
    }

    static func protocolError(_ error: ConfigFileEditor.EditError, file: URL) -> ProtocolError {
        switch error {
        case .invalid(let name, let reason):
            ProtocolError(code: .configFileInvalid, message: "\(name) isn't valid JSON5: \(reason)")
        case .notRegularFile(let name, let reason):
            ProtocolError(code: .configFileInvalid, message: "\(name) \(reason)")
        case .io(let reason):
            ProtocolError(code: .internalError, message: "Couldn't write \(file.lastPathComponent): \(reason)")
        }
    }
}
