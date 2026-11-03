import Foundation

/// Launch arguments the UI tests use, and the hosted-unit-test guard. All are honoured in Debug builds only, so a
/// Release app can't be steered by them.
struct LaunchOptions: Equatable, Sendable {
    /// `-UITesting`: the app is under test (connects to the harness daemon in `PERCOLATOR_HOME`).
    var isUITesting = false
    /// `-SkipDaemonRegistration`: don't register the LaunchAgent; the harness runs its own daemon.
    var skipDaemonRegistration = false
    /// The Debug app is hosting the unit tests (`XCTestConfigurationFilePath` is set and it isn't a UI-test launch):
    /// it neither registers the agent nor connects, so a test run never touches the real `~/.percolator-dev` daemon.
    var isUnitTesting = false
    /// `-PercolatorUITestAttachFile <path>` (with `-UITesting` only, #130): the composer's Add Files… attaches this file
    /// without the open panel.
    var uiTestAttachFile: URL?

    /// Whether the app registers the LaunchAgent at launch.
    var registersDaemon: Bool { !skipDaemonRegistration && !isUnitTesting }
    /// Whether the app connects its store to the daemon at launch.
    var connectsToDaemon: Bool { !isUnitTesting }

    init(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        #if DEBUG
        isUITesting = arguments.contains("-UITesting")
        skipDaemonRegistration = arguments.contains("-SkipDaemonRegistration")
        isUnitTesting = !isUITesting && environment["XCTestConfigurationFilePath"] != nil
        if isUITesting, let flag = arguments.firstIndex(of: "-PercolatorUITestAttachFile"), flag + 1 < arguments.count {
            uiTestAttachFile = URL(fileURLWithPath: arguments[flag + 1])
        }
        #endif
    }
}
