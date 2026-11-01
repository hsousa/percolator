import Foundation
import PercolatorProtocol

/// Whether the daemon executable reads the System accounts' sign-in state at startup. On in Release; a DEBUG daemon
/// turns it off with `PERCOLATOR_SYSTEM_STATUS=0` (UI-test daemons do unless a test needs the state).
public enum SystemStatusSwitch {
    public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild) -> Bool {
        guard debug else { return true }
        return environment["PERCOLATOR_SYSTEM_STATUS"] != "0"
    }
}
