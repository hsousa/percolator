import Foundation
import PercolatorProtocol

/// Whether the daemon executable's remote listener binds port 0 (any free port) whatever `remote.port` says (#780). Never
/// in Release; a DEBUG daemon does with `PERCOLATOR_REMOTE_ANY_PORT=1`, which the UI harness daemons set so no port is
/// picked for them beforehand. `remote.status` keeps the configured `port`; `listening` names the port really bound.
public enum RemoteAnyPortSwitch {
    public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild) -> Bool {
        debug && environment["PERCOLATOR_REMOTE_ANY_PORT"] == "1"
    }
}
