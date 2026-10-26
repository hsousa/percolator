import Foundation

/// Replaces This Mac's daemon with the copy this app embeds. Stops the daemon's live terminals and agents.
@MainActor
protocol DaemonReplacing: AnyObject, Sendable {
    func restart() async
}

/// Under `-UITesting` with no launcher (the harness owns the daemon): records the request in
/// `<home>/ui-test-replace-requested` for the UI test to read, and replaces nothing.
@MainActor
final class UITestDaemonReplacer: DaemonReplacing {
    static let markerName = "ui-test-replace-requested"
    let home: URL

    init(home: URL) { self.home = home }

    func restart() async {
        let marker = home.appending(path: Self.markerName)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? Data().write(to: marker, options: .atomic)
    }
}
