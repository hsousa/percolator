import Foundation

/// `percolatord`'s command line, as the LaunchAgent passes it (split forms only; `--flag=value` is ignored):
/// - `--menu-bar <path>` (#110): the menu bar helper's executable, relative to the daemon's own directory
///   (`Contents/Helpers`) unless absolute.
/// - `--person-service <name>` (ADR 0005, #489): the plist's MachService the person rendezvous listens on.
///
/// Anything wrong is reported in `problems` and leaves the daemon without that piece, never without a start.
public struct DaemonArguments: Equatable, Sendable {
    /// The helper to supervise (`--menu-bar <path>`), resolved; nil without the flag or with a malformed one.
    public var menuBarHelper: URL?
    /// The person rendezvous's Mach service; nil without the flag or with a malformed one (no person can be verified).
    public var personService: String?
    /// What was wrong with the arguments, for the log (the daemon still starts).
    public var problems: [String] = []

    public init(_ arguments: [String], executableDirectory: URL? = ExecutableLocation.directory()) {
        switch Self.value(of: "--menu-bar", in: arguments) {
        case nil:
            break
        case .some(nil):
            problems.append("--menu-bar needs the helper's path; no menu bar helper")
        case .some(let value?):
            if value.hasPrefix("/") {
                menuBarHelper = URL(fileURLWithPath: value)
            } else if let executableDirectory {
                menuBarHelper = executableDirectory.appending(path: value)
            } else {
                problems.append("can't resolve --menu-bar \(value): the daemon's own path is unknown")
            }
        }
        switch Self.value(of: "--person-service", in: arguments) {
        case nil:
            break
        case .some(nil):
            problems.append("--person-service needs the Mach service name; no person rendezvous")
        case .some(let value?):
            personService = value
        }
    }

    /// nil: no flag; `.some(nil)`: the flag without a usable value.
    private static func value(of flag: String, in arguments: [String]) -> String?? {
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        let next = arguments.index(after: index)
        let value = next < arguments.endIndex ? arguments[next] : ""
        return .some(value.isEmpty || value.hasPrefix("--") ? nil : value)
    }
}
