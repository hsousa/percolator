import Foundation
import PercolatorProtocol

/// Resolves a project's config; the local layer is trusted only when git doesn't track it (#26), and the repo's committed
/// commands are applied only while they hash to what the person approved for the project (#37).
struct ProjectConfigs: Sendable {
    let loader: ConfigLoader
    let worktrees: WorktreeService

    func config(for project: Project) async -> ResolvedConfig {
        await resolve(project).config
    }

    /// The raw per-file layers for the settings view, whether git tracks `.percolator.local.json`, the trust, and the
    /// merged config, and every issue of the read, all from one read.
    func layers(for project: Project) async -> Read {
        await resolve(project)
    }

    /// One read of a project's config files.
    struct Read: Sendable {
        var config: ResolvedConfig
        var trust: ConfigLoader.Trust
        var localTracked: Bool
        var layers: ConfigLoader.ConfigLayers
        var issues: [ConfigIssue]
    }

    /// The project's trust, evaluated from the repo's files now.
    func trustStatus(for project: Project) async -> ProjectTrustStatus {
        Self.status(of: await resolve(project).trust, project: project)
    }

    /// The trust status a read's `trust` gives the project.
    static func status(of trust: ConfigLoader.Trust, project: Project) -> ProjectTrustStatus {
        let state: TrustState
        if trust.items.isEmpty {
            state = .noCommands
        } else if trust.honoured {
            state = .trusted
        } else {
            state = project.trustedConfigHash == nil ? .untrusted : .changed
        }
        return ProjectTrustStatus(projectID: project.id, state: state, hash: trust.hash, items: trust.items)
    }

    enum LocalFileKind { case absent, regular, other }

    /// What `file` is, not following a final symbolic link (`lstat`); an unreadable entry counts as `other`, and so does
    /// a regular file whose on-disk name isn't exactly `file`'s (a case-insensitive volume finds `.Percolator.Local.json`
    /// under the local file's name, #516).
    static func localFileKind(_ file: URL) -> LocalFileKind {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return errno == ENOENT ? .absent : .other }
        guard info.st_mode & S_IFMT == S_IFREG,
              let names = try? FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path),
              names.contains(file.lastPathComponent)
        else { return .other }
        return .regular
    }

    private func resolve(_ project: Project) async -> Read {
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        guard project.isGitRepository else {
            let result = loader.loadWithTrust(
                repositoryRoot: nil, approvedHash: nil, userSettings: project.userSettings, userSettingsRoot: root
            )
            return Read(config: result.config, trust: result.trust, localTracked: false, layers: result.layers, issues: result.issues)
        }
        let local = root.appending(path: ConfigLoader.localFileName)
        // A symbolic link (dangling or not), other non-regular local file or case variant is treated as tracked: the repo can commit
        // it, its content isn't the person's, and the daemon won't write through it (`localTracked` → the UI warns).
        let tracked: Bool = switch Self.localFileKind(local) {
        case .absent: false
        case .regular: await worktrees.isTracked(local, repository: root)
        case .other: true
        }
        let result = loader.loadWithTrust(
            repositoryRoot: root, trustsLocalLayer: !tracked, approvedHash: project.trustedConfigHash, userSettings: project.userSettings,
            userSettingsRoot: root
        )
        return Read(config: result.config, trust: result.trust, localTracked: tracked, layers: result.layers, issues: result.issues)
    }
}
