import Foundation

/// Launch arguments the UI tests use (#431). Honoured in Debug builds only, so a Release app can't be steered by them.
struct LaunchOptions: Equatable, Sendable {
    /// `-UITesting`: hosts and secrets live in a fresh temporary directory and memory for this launch only; the App
    /// Group and keychain are never touched.
    var isUITesting = false
    /// `-PercolatorPairingLink <link>` (with `-UITesting` only): the app adds the host from this invitation link at
    /// launch, so it pairs with the harness daemon without UI.
    var pairingLink: String?

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        #if DEBUG
        isUITesting = arguments.contains("-UITesting")
        if isUITesting, let flag = arguments.firstIndex(of: "-PercolatorPairingLink"), flag + 1 < arguments.count {
            pairingLink = arguments[flag + 1]
        }
        #endif
    }
}
