import Foundation
import PercolatorProtocol
import os

/// `project.setPanelSetting` (ADR 0058, #1565): writes one setting of one panel to the project's User (`.percolator.local.json`,
/// or `Project.userSettings` outside git) and/or Shared (`.percolator.json`) layer, then refreshes `Project.settings`.
extension SessionManager {
    public func setPanelSetting(_ params: SetPanelSettingParams) async throws -> Project {
        try await inFileOrder(params.projectID) { try await $0.writePanelSetting(params) }
    }

    /// One write of a project's config files or approvals at a time, in call order: each judges the approvals from what the
    /// one before it left, so changes made together never read as somebody else's edit. Never call it from inside `write`.
    func inFileOrder(
        _ project: ProjectID, _ write: @escaping @Sendable (isolated SessionManager) async throws -> Project
    ) async throws -> Project {
        let previous = projectFileWrites[project]
        let task = Task { () -> Result<Project, any Error> in
            _ = await previous?.value
            do { return .success(try await write(self)) } catch { return .failure(error) }
        }
        projectFileWrites[project] = task
        let result = await task.value
        if projectFileWrites[project] == task { projectFileWrites[project] = nil }
        return try result.get()
    }

    /// Validates both sides first (nothing is written when one fails), then writes Shared before User. A failure after the
    /// Shared write still refreshes the settings, then throws. A prop the person writes keeps the approval of the file it goes
    /// to only when that was honoured before and nothing but that value changed (`repinAllowedExactly`).
    private func writePanelSetting(_ params: SetPanelSettingParams) async throws -> Project {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        guard params.user != nil || params.shared != nil else {
            throw ProtocolError(code: .invalidRequest, message: "Nothing to change for \(params.panel)")
        }
        if params.shared != nil, !project.isGitRepository {
            throw ProtocolError(code: .invalidRequest, message: "\(project.name) isn't a git repository, so it has no shared settings")
        }
        let snapshot = await configs.layers(for: project)
        let (panel, field) = (params.panel, params.field)
        let local = project.isGitRepository ? snapshot.layers.local : PercolatorConfig(userSettings: project.userSettings ?? ProjectUserSettings())
        let savedUser = local?.panels?.byName[panel]?.props, savedShared = snapshot.layers.shared?.panels?.byName[panel]?.props
        func checked(_ value: HostSettingValue?, _ saved: [String: JSONValue]?) throws(ProtocolError) -> PanelWrite? {
            guard let value else { return nil }
            let json = try HostSettingsService.panelValue(field, panel: panel, value, saved: saved, key: "\(panel)'s \(field.rawValue)")
            var props = saved ?? [:]
            if case .prop(let name) = field { props[name] = if case .json(let new) = value { new } else { nil } }
            return PanelWrite(value: value, json: json, propsAfter: props)
        }
        let user = try checked(params.user, savedUser)
        let shared = try checked(params.shared, savedShared)

        let sessions = await store.sessions(in: project.id)
        var mutation: ProjectMutation?
        if let user, !project.isGitRepository { mutation = { Self.set(field, of: panel, to: user.value, in: &$0) } }
        var failure: (any Error)?
        if project.isGitRepository {
            do {
                if user?.json != nil { await excludeLocalFile(of: project) }
                try writeFiles(user: user, shared: shared, panel: panel, field: field, project: project)
                // What the project kept from before git would show through a removal.
                if user != nil { mutation = { Self.set(field, of: panel, to: .unset, in: &$0) } }
            } catch {
                failure = error
            }
            if failure == nil, case .prop = field,
               let repin = await panelRepin(project, before: snapshot, panel: panel, user: user, shared: shared) {
                mutation = Self.combine(mutation, repin)
            }
        }
        let previous: ResolvedConfig?
        do {
            previous = try await projectSettings.update(project.id, mutation).previous
        } catch {
            previous = await projectSettings.refreshReportingPrevious(project.id).previous
            failure = failure ?? ProtocolError(code: .internalError, message: "Couldn't save the project's settings: \(error.localizedDescription)")
        }
        // The refresh may have read other edits of the files too, before their watcher did.
        await reconcileAgents(previousConfig: previous ?? snapshot.config, sessions: sessions)
        await pruneIfPoolConfigChanged(project.id, previous: previous ?? snapshot.config)
        if let failure { throw failure }
        guard let stored = await store.project(project.id) else {
            throw ProtocolError(code: .notFound, message: "No such project \(project.id)")
        }
        return stored
    }

    /// One side's checked change: what the request gave, what the file gets (nil: removed) and the panel's props after it.
    struct PanelWrite {
        var value: HostSettingValue
        var json: ConfigFileEditor.JSONValue?
        var propsAfter: [String: JSONValue]
    }

    private func excludeLocalFile(of project: Project) async {
        do {
            try await GitExclude.ensureLocalFileExcluded(root: URL(fileURLWithPath: project.path, isDirectory: true))
        } catch {
            Self.logger.warning("Couldn't exclude \(ConfigLoader.localFileName, privacy: .public) in \(project.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    private func writeFiles(user: PanelWrite?, shared: PanelWrite?, panel: String, field: PanelSettingField, project: Project) throws {
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let keyPath = HostSettingsService.panelKeyPath(panel, field)
        for (write, name) in [(shared, ConfigLoader.repositoryFileName), (user, ConfigLoader.localFileName)] {
            guard let write else { continue }
            let file = root.appending(path: name)
            do {
                try ConfigFileEditor.apply(file: file) { text in
                    // An unset leaves no empty table behind.
                    [(write.json == nil ? HostSettingsService.prunedKeyPath(keyPath, in: text) : keyPath, write.json)]
                }
            } catch {
                throw Self.protocolError(error, file: file)
            }
        }
    }

    /// The approvals that follow the props just written: of the shared gate (`.percolator.json`, a tracked local file) and of an
    /// untracked local file, each only when `repinAllowedExactly`.
    private func panelRepin(
        _ project: Project, before: ProjectConfigs.Read, panel: String, user: PanelWrite?, shared: PanelWrite?
    ) async -> ProjectMutation? {
        func item(_ write: PanelWrite?, _ file: String) -> TrustWrite? {
            write.map { TrustWrite(file: file, key: PanelsConfig.trustKey(panel), value: PanelsConfig.trustedText(of: $0.propsAfter)) }
        }
        let own = item(user, ConfigLoader.localFileName)
        let sharedWrites = [item(shared, ConfigLoader.repositoryFileName), before.localTracked ? own : nil].compactMap(\.self)
        let localWrites = [before.localTracked ? nil : own].compactMap(\.self)
        let after = await configs.layers(for: project)
        guard after.localTracked == before.localTracked else { return nil }
        func follows(_ before: ConfigLoader.Gate, _ after: ConfigLoader.Gate, _ writes: [TrustWrite]) -> Bool {
            !writes.isEmpty && Self.repinAllowedExactly(before: before.items, beforeHonoured: before.honoured, after: after.items, wrote: writes)
        }
        let sharedFollows = follows(before.trust.shared, after.trust.shared, sharedWrites)
        let localFollows = follows(before.trust.local, after.trust.local, localWrites)
        guard sharedFollows || localFollows else { return nil }
        let (sharedHash, localHash) = (after.trust.shared.hash, after.trust.local.hash)
        return { project in
            if sharedFollows { project.trustedConfigHash = sharedHash }
            if localFollows { project.trustedLocalHash = localHash }
        }
    }

    /// Sets (or removes, `.unset`) `field` of `panel` in the project's `userSettings`; an emptied map goes.
    private static func set(_ field: PanelSettingField, of panel: String, to value: HostSettingValue, in project: inout Project) {
        var settings = project.userSettings ?? ProjectUserSettings()
        var own = settings.panels?[panel] ?? PanelSettings()
        switch (field, value) {
        case (.refresh, .string(let mode)): own.refresh = PanelRefreshMode(rawValue: mode)
        case (.refresh, _): own.refresh = nil
        case (.every, .int(let seconds)): own.every = seconds
        case (.every, _): own.every = nil
        case (.prop(let name), .json(let new)): own.props = (own.props ?? [:]).merging([name: new]) { $1 }
        case (.prop(let name), _):
            own.props?[name] = nil
            if own.props?.isEmpty == true { own.props = nil }
        }
        var panels = settings.panels ?? [:]
        panels[panel] = own.isEmpty ? nil : own
        settings.panels = panels.isEmpty ? nil : panels
        project.userSettings = settings.isEmpty ? nil : settings
    }
}
