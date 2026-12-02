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
    /// `-PercolatorDarkAppearance` (with `-UITesting` only, #1185): the app is dark whatever the system's appearance, so
    /// the marketing captures get both from one VM (the `-AppleInterfaceStyle` argument doesn't reach `NSApp`).
    var forcesDarkAppearance = false

    /// Whether the app registers the LaunchAgent at launch.
    var registersDaemon: Bool { !skipDaemonRegistration && !isUnitTesting }
    /// Whether the app connects its store to the daemon at launch.
    var connectsToDaemon: Bool { !isUnitTesting }
    /// Whether the main window opens at launch and windows are restored: never in a hosted unit-test run (#883), which
    /// would show a window on every run (the host shares the Debug app's saved windows).
    var opensWindows: Bool { !isUnitTesting }
    /// `PERCOLATOR_HOME` is set: the socket may belong to a daemon other than this build's LaunchAgent.
    var overridesHome = false
    /// Whether each connect asks the LaunchAgent's rendezvous for a person ticket (ADR 0005): only when the socket is that
    /// agent's daemon. A harness daemon (UI tests, `-SkipDaemonRegistration`, `PERCOLATOR_HOME`) has no rendezvous, and a
    /// message to the agent's MachService would launch the agent's daemon.
    var fetchesPersonTicket: Bool { registersDaemon && !isUITesting && !overridesHome }

    init(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        overridesHome = !(environment["PERCOLATOR_HOME"] ?? "").isEmpty
        #if DEBUG
        isUITesting = arguments.contains("-UITesting")
        skipDaemonRegistration = arguments.contains("-SkipDaemonRegistration")
        isUnitTesting = !isUITesting && environment["XCTestConfigurationFilePath"] != nil
        if isUITesting, let flag = arguments.firstIndex(of: "-PercolatorUITestAttachFile"), flag + 1 < arguments.count {
            uiTestAttachFile = URL(fileURLWithPath: arguments[flag + 1])
        }
        forcesDarkAppearance = isUITesting && arguments.contains("-PercolatorDarkAppearance")
        #endif
    }
}
