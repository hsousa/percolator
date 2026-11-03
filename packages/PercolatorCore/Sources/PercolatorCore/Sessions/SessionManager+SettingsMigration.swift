import Foundation
import PercolatorProtocol

/// Startup migration (#248): an older daemon's `Project.tint`/`agentDefaults` move to the User layer. Never writes
/// `.percolator.json`.
extension SessionManager {
    /// For each project with legacy values, or (git) a non-empty migration fallback (`userSettings`): git → the values go
    /// into `.percolator.local.json` for the keys it doesn't set (`flushToLocalFile`: not `agent.permissionMode` into a
    /// tracked file, which stays in `userSettings`); a failure (folder missing, read-only, invalid file) → the values not
    /// written go into `userSettings` (keys already there keep theirs), warning logged, retried at the next start.
    /// Non-git → `userSettings`. Legacy fields cleared and `userSettings` set in one store update (one upsert, with the
    /// settings). Runs before serving.
    func migrateLegacySettings() async {
        for project in await store.projects {
            let hasLegacy = project.tint != nil || project.agentDefaults != nil
            if !hasLegacy, !(await needsRetry(project)) { continue }
            await migrate(project)
        }
    }

    /// A git project whose `userSettings` fallback could still move into the local file: not when it holds only keys
    /// `flushToLocalFile` would keep (`permissionMode` beside a tracked local file), which a re-run changes nothing for.
    private func needsRetry(_ project: Project) async -> Bool {
        guard project.isGitRepository, let fallback = project.userSettings, !fallback.isEmpty else { return false }
        let movable = ProjectSettingKey.allCases.filter { fallback[$0] != nil && $0 != .permissionMode }
        if !movable.isEmpty { return true }
        return !(await configs.layers(for: project).localTracked)
    }

    /// The legacy fields as User-layer values; an invalid tint is dropped (logged).
    static func legacyValues(of project: Project) -> ProjectUserSettings {
        var values = ProjectUserSettings()
        if let tint = project.tint {
            if let normalized = TintHex.normalized(tint) {
                values.tint = normalized
            } else {
                logger.warning("Dropping \(project.name, privacy: .public)'s invalid legacy tint \(tint, privacy: .public)")
            }
        }
        values.model = project.agentDefaults?.model
        values.effort = project.agentDefaults?.effort
        values.permissionMode = project.agentDefaults?.permissionMode
        return values
    }

    private func migrate(_ project: Project) async {
        let fallback = project.userSettings ?? ProjectUserSettings()
        // What the User layer gets: the fallback, legacy values filling the keys it doesn't set.
        var values = fallback
        let legacy = Self.legacyValues(of: project)
        for key in ProjectSettingKey.allCases {
            if values[key] == nil {
                values[key] = legacy[key]
            } else if let old = legacy[key], old != values[key] {
                Self.logger.warning("Dropping \(project.name, privacy: .public)'s legacy \(key.rawValue, privacy: .public): the User layer already sets it")
            }
        }
        var flush = LocalFlush()
        var succeeded = false
        if project.isGitRepository {
            let root = URL(fileURLWithPath: project.path, isDirectory: true)
            let localTracked = await configs.layers(for: project).localTracked
            // A missing folder fails the flush below anyway (one warning, not two).
            if FileManager.default.fileExists(atPath: project.path) {
                do {
                    try await GitExclude.ensureLocalFileExcluded(root: root)
                } catch {
                    Self.logger.warning("Couldn't exclude \(ConfigLoader.localFileName, privacy: .public) in \(project.path, privacy: .public): \(String(describing: error), privacy: .public)")
                }
            }
            do {
                try flushToLocalFile(values, root: root, localTracked: localTracked, into: &flush)
                succeeded = true
            } catch {
                let file = ConfigLoader.localFileName
                Self.logger.warning(
                    "Couldn't move \(project.name, privacy: .public)'s settings into \(file, privacy: .public); kept in the project: \(String(describing: error), privacy: .public)"
                )
            }
        }
        let mutation: ProjectMutation = { [flush, succeeded, values] project in
            project.tint = nil
            project.agentDefaults = nil
            var current = project.userSettings ?? ProjectUserSettings()
            for key in ProjectSettingKey.allCases {
                // Written, or shadowed by a value the file already sets: the fallback's copy goes (unless edited since).
                if flush.written.contains(key) || (succeeded && !flush.kept.contains(key)) {
                    if current[key] == fallback[key] { current[key] = nil }
                } else if current[key] == nil {
                    current[key] = values[key]
                }
            }
            project.userSettings = current.isEmpty ? nil : current
        }
        do {
            try await projectSettings.update(project.id, mutation)
        } catch {
            Self.logger.error("Couldn't save \(project.name, privacy: .public)'s migrated settings: \(error.localizedDescription, privacy: .public)")
        }
    }
}
