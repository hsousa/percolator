import Foundation

/// Where a Percolator install keeps its files, shared by the daemon and its clients so both agree on the socket without
/// either depending on the other. A Debug build uses `~/.percolator-dev` and a Release build `~/.percolator`, so a Debug app
/// and daemon run beside a stable install without touching it; `PERCOLATOR_HOME` overrides both.
public enum PercolatorHome {
    public static let releaseDirectoryName = ".percolator"
    public static let debugDirectoryName = ".percolator-dev"

    /// True when this module was compiled in the Debug configuration (the same one the rest of the build uses).
    public static let isDebugBuild: Bool = {
        #if DEBUG
        true
        #else
        false
        #endif
    }()

    #if os(macOS)
    /// macOS only: iOS has no local daemon (ADR 0002), so no install directory or socket.
    public static func root(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        debug: Bool = isDebugBuild
    ) -> URL {
        if let override = environment["PERCOLATOR_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return homeDirectory.appending(path: debug ? debugDirectoryName : releaseDirectoryName, directoryHint: .isDirectory)
    }
    #endif

    public static let socketFileName = "daemon.sock"

    /// `sockaddr_un.sun_path` holds 104 bytes including the terminating NUL. Daemon and clients both refuse a longer path.
    public static let maxSocketPathBytes = 103

    #if os(macOS)
    /// The daemon socket under `root`, so a client reaches the daemon without depending on `PercolatorCore`.
    public static func socket(root: URL = PercolatorHome.root()) -> URL {
        root.appending(path: socketFileName)
    }
    #endif
}
