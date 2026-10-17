import Foundation
import PercolatorProtocol

/// A DEBUG-only way to run the daemon with a scripted shell (`PERCOLATOR_TERMINAL_SHELL`), so UI tests never spawn a
/// real login shell. A Release daemon ignores the variable.
public enum TerminalShellOverride {
    public static func url(environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild) -> URL? {
        guard debug, let path = environment["PERCOLATOR_TERMINAL_SHELL"], !path.isEmpty,
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }
}
