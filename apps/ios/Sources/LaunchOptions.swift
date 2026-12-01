import Foundation

/// Launch arguments for tests and recordings (#431, #433). Honoured in Debug builds only, so a Release app can't be
/// steered by them.
struct LaunchOptions: Equatable, Sendable {
    /// `-UITesting`: hosts and secrets live in a fresh temporary directory and memory for this launch only; the App
    /// Group and keychain are never touched.
    var isUITesting = false
    /// `-PercolatorPairingLink <link>` (with `-UITesting` only): the app adds the host from this invitation link at
    /// launch, so it pairs with the harness daemon without UI.
    var pairingLink: String?
    /// `-PercolatorScanLink <link>`: the stand-in scanner (Debug, no camera: the simulator) starts with this link, so
    /// pairing can be exercised and recorded through the same path as a scan.
    var scanLink: String?

    /// `-PercolatorDemo` (Debug): the app starts in the demo (#485), what simulator screenshots and recordings use.
    var startsDemo = false
    /// `-PercolatorDemoScreenshot` (with `-PercolatorDemo`): the demo bar stays hidden, for clean store screenshots.
    var hidesDemoBar = false

    /// `-PercolatorUITestAttachFile <path>` (with `-UITesting` only): the composer's Files attaches this file without the
    /// system picker.
    var attachFile: URL?

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        #if DEBUG
        isUITesting = arguments.contains("-UITesting")
        if isUITesting { pairingLink = Self.value(of: "-PercolatorPairingLink", in: arguments) }
        if isUITesting { attachFile = Self.value(of: "-PercolatorUITestAttachFile", in: arguments).map { URL(filePath: $0) } }
        scanLink = Self.value(of: "-PercolatorScanLink", in: arguments)
        startsDemo = arguments.contains("-PercolatorDemo")
        hidesDemoBar = startsDemo && arguments.contains("-PercolatorDemoScreenshot")
        #endif
    }

    private static func value(of flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}
