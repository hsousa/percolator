import Foundation
import PercolatorProtocol

/// Everything Percolator stores on disk lives under `root`: `~/.percolator` (`~/.percolator-dev` in a Debug build), or
/// `$PERCOLATOR_HOME` (see `PercolatorHome`).
public struct PercolatorPaths: Sendable, Equatable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static func `default`(environment: [String: String] = ProcessInfo.processInfo.environment) -> PercolatorPaths {
        PercolatorPaths(root: PercolatorHome.root(environment: environment))
    }

    public var configFile: URL { root.appending(path: "config.json") }
    public var socket: URL { root.appending(path: PercolatorHome.socketFileName) }
    public var lockFile: URL { root.appending(path: "daemon.lock") }
    public var processGroupsFile: URL { root.appending(path: "process-groups.json") }
    public var hostFile: URL { root.appending(path: "host.json") }
    public var projectsRoot: URL { root.appending(path: "projects", directoryHint: .isDirectory) }
    public var worktreesRoot: URL { root.appending(path: "worktrees", directoryHint: .isDirectory) }
    /// Removed worktrees waiting for deletion (#606): beside `worktreesRoot` (same volume, so the move is a rename), never
    /// inside it, where a project's worktree folder could carry the same name.
    public var worktreeTrashRoot: URL { root.appending(path: "worktree-trash", directoryHint: .isDirectory) }
    /// The merge queue's own worktrees and run logs (#1590, ADR 0061), one folder per project.
    public var mergeQueueRoot: URL { root.appending(path: "merge-queue", directoryHint: .isDirectory) }
    /// Throwaway worktrees the setup chat tests a project's setup in (#1383); swept at startup.
    public var setupTestsRoot: URL { root.appending(path: "setup-tests", directoryHint: .isDirectory) }
    /// Pictures of unsent page notes (#1644), one folder per browser tab (`TabNotesStore`).
    public var browserNotesRoot: URL { root.appending(path: "browser-notes", directoryHint: .isDirectory) }
    /// The same for simulator tabs (#1648).
    public var simulatorNotesRoot: URL { root.appending(path: "simulator-notes", directoryHint: .isDirectory) }
    public var accountsRoot: URL { root.appending(path: "accounts", directoryHint: .isDirectory) }
    /// The daemon database (ADR 0026); its WAL companions sit beside it.
    public var databaseFile: URL { root.appending(path: "daemon.sqlite") }
    /// Daily database backups and damaged files kept aside (#868).
    public var databaseBackupsRoot: URL { root.appending(path: "backups", directoryHint: .isDirectory) }
    public var remoteRoot: URL { root.appending(path: "remote", directoryHint: .isDirectory) }
    public var hostKeyFile: URL { remoteRoot.appending(path: "host.key") }
    public var logsRoot: URL { root.appending(path: "logs", directoryHint: .isDirectory) }
    /// Rendered icon thumbnails (`IconThumbnailCache`, #133): disposable.
    public var iconCacheRoot: URL { root.appending(path: "icon-cache", directoryHint: .isDirectory) }
    /// Rendered simulator device frames (`DeviceChromeCache`, #351): disposable.
    public var deviceChromeCacheRoot: URL { root.appending(path: "device-chrome-cache", directoryHint: .isDirectory) }
    /// Where Claude sign-ins keep their `BROWSER` capture dirs (`LoginBrowserCapture`; 0700, swept at startup).
    public var loginScratchRoot: URL { root.appending(path: "tmp/login", directoryHint: .isDirectory) }
    /// Daemon simulator state (#1060): `uses/` = the use locks this home's daemons share (`SimUseStore`, #1029).
    public var simulatorState: URL { root.appending(path: "simulators", directoryHint: .isDirectory) }
    /// The person's host panels (ADR 0050, `PanelCatalog`): one folder per panel, holding its `panel.json`.
    public var panels: URL { root.appending(path: "panels", directoryHint: .isDirectory) }
    /// The bundled panels' folders (`BundledPanels.install`, #1433): written by the daemon at start, never edited.
    public var bundledPanels: URL { root.appending(path: "bundled-panels", directoryHint: .isDirectory) }
    /// The bundled files each customized host panel came from (`PanelCustomizer`, #1430): written by the daemon, never edited.
    public var panelOrigins: URL { root.appending(path: "panel-origins", directoryHint: .isDirectory) }
    /// Each panel's own writable folder (`PERCOLATOR_PANEL_CACHE`, `PanelRunner.cache(for:project:)`): disposable.
    public var panelCache: URL { root.appending(path: "panel-cache", directoryHint: .isDirectory) }
    /// The panel JSON Schemas (`PanelSchema.install`) authors point editors at: rewritten when they change.
    public var schemas: URL { root.appending(path: "schemas", directoryHint: .isDirectory) }
    /// This home's `XCSLOT_HOME` (`XcslotHome`, ADR 0030): the store is `v1/` inside it.
    public var xcslotHome: URL { root.appending(path: "xcslot", directoryHint: .isDirectory) }
    /// The daemon-managed `xcodebuild`/`swift`/`xcrun` shims (`DaemonShims`), first on agent and terminal PATH.
    public var xcslotShims: URL { root.appending(path: "xcslot/shims", directoryHint: .isDirectory) }
    /// The zsh startup wrapper (`ZshWrapper`), `ZDOTDIR` of agents and terminals while the shims are on.
    public var xcslotZsh: URL { root.appending(path: "xcslot/zsh", directoryHint: .isDirectory) }
    /// Agents' MCP config files (`McpServerSetup`; 0700, files 0600, removed when their launch ends, swept at startup).
    public var mcpRoot: URL { root.appending(path: "tmp/mcp", directoryHint: .isDirectory) }

    /// True for a name that is safe as one path component under the root: not empty, at most 128 bytes, not starting with
    /// `.`, and only `[A-Za-z0-9._-]` (so no `/`, NUL, or `..`). IDs come from hand-editable files, so every ID used to
    /// build a path goes through this.
    public static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 128 && !name.hasPrefix(".")
            && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2E || $0 == 0x2D || $0 == 0x5F }
    }

    /// Where the project's files live. An ID that isn't a safe file name (`StateStore.load` skips such projects, so none
    /// is ever in memory) maps to a fixed inert directory instead of escaping `projectsRoot`.
    public func projectDirectory(_ id: ProjectID) -> URL {
        let name = Self.isSafeFileName(id.local) ? id.local : "invalid-project-id"
        return projectsRoot.appending(path: name, directoryHint: .isDirectory)
    }

    /// Creates the root and forces it to 0700 on every call, not only on creation: it holds the
    /// daemon socket and state, so it must stay private to the user.
    public func createRoot() throws {
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        guard chmod(root.path, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM)
        }
    }

    /// Creates `remote/` and forces it to 0700 on every call: it holds the host key.
    public func createRemoteRoot() throws {
        try createRoot()
        try FileManager.default.createDirectory(
            at: remoteRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        guard chmod(remoteRoot.path, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM)
        }
    }

    public func createDirectories() throws {
        try createRoot()
        for directory in [projectsRoot, worktreesRoot, logsRoot] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }
}
