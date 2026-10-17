import Foundation
import PercolatorProtocol

/// Everything Percolator stores on disk lives under `root` (`~/.percolator`, or `$PERCOLATOR_HOME`).
public struct PercolatorPaths: Sendable, Equatable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static func `default`(environment: [String: String] = ProcessInfo.processInfo.environment) -> PercolatorPaths {
        if let override = environment["PERCOLATOR_HOME"], !override.isEmpty {
            return PercolatorPaths(root: URL(fileURLWithPath: override, isDirectory: true))
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return PercolatorPaths(root: home.appending(path: ".percolator", directoryHint: .isDirectory))
    }

    /// `sockaddr_un.sun_path` holds 104 bytes including the terminating NUL.
    public static let maxSocketPathBytes = 103

    public var configFile: URL { root.appending(path: "config.json") }
    public var socket: URL { root.appending(path: "daemon.sock") }
    public var lockFile: URL { root.appending(path: "daemon.lock") }
    public var processGroupsFile: URL { root.appending(path: "process-groups.json") }
    public var hostFile: URL { root.appending(path: "host.json") }
    public var projectsRoot: URL { root.appending(path: "projects", directoryHint: .isDirectory) }
    public var worktreesRoot: URL { root.appending(path: "worktrees", directoryHint: .isDirectory) }
    public var logsRoot: URL { root.appending(path: "logs", directoryHint: .isDirectory) }

    public func projectDirectory(_ id: ProjectID) -> URL {
        projectsRoot.appending(path: id.local, directoryHint: .isDirectory)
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

    public func createDirectories() throws {
        try createRoot()
        for directory in [projectsRoot, worktreesRoot, logsRoot] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }
}
