import Foundation

/// Launch arguments the UI tests use. Both are honoured in Debug builds only, so a Release app can't be steered by
/// them.
struct LaunchOptions: Equatable, Sendable {
    /// `-UITesting`: the app is under test (connects to the harness daemon in `PERCOLATOR_HOME`).
    var isUITesting = false
    /// `-SkipDaemonRegistration`: don't register the LaunchAgent; the harness runs its own daemon.
    var skipDaemonRegistration = false

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        #if DEBUG
        isUITesting = arguments.contains("-UITesting")
        skipDaemonRegistration = arguments.contains("-SkipDaemonRegistration")
        #endif
    }
}
