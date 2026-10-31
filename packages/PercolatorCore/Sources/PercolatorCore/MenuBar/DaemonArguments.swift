import Foundation

/// `percolatord`'s command line. Only `--menu-bar <path>` is read (the LaunchAgent passes it, #110; the split form only, `--menu-bar=<path>` is ignored): the menu bar
/// helper's executable, relative to the daemon's own directory (`Contents/Helpers`) unless absolute. Anything wrong is
/// reported in `problems` and leaves the daemon without a helper, never without a start.
public struct DaemonArguments: Equatable, Sendable {
    /// The helper to supervise (`--menu-bar <path>`), resolved; nil without the flag or with a malformed one.
    public var menuBarHelper: URL?
    /// What was wrong with the arguments, for the log (the daemon still starts).
    public var problems: [String] = []

    public init(_ arguments: [String], executableDirectory: URL? = ExecutableLocation.directory()) {
        guard let flag = arguments.firstIndex(of: "--menu-bar") else { return }
        let value = arguments.index(after: flag) < arguments.endIndex ? arguments[arguments.index(after: flag)] : ""
        guard !value.isEmpty, !value.hasPrefix("--") else {
            problems.append("--menu-bar needs the helper's path; no menu bar helper")
            return
        }
        if value.hasPrefix("/") {
            menuBarHelper = URL(fileURLWithPath: value)
        } else if let executableDirectory {
            menuBarHelper = executableDirectory.appending(path: value)
        } else {
            problems.append("can't resolve --menu-bar \(value): the daemon's own path is unknown")
        }
    }
}
