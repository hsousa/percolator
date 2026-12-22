import Foundation
import PercolatorClient
import PercolatorProtocol

extension FixtureDaemon {
    /// The program a fixture panel runs: a shell from the system printing its folder's `tree.json` (no executable of
    /// its own, as the Mac's `PanelTabUITests`). Each run first appends its stdin as one line to `panelEvents` in the
    /// project's `.git` (outside the panel folder: a write there would rerun it; read through `POST /daemons/<id>/file`),
    /// so a test sees what a click ran. A toolbar toggle `slow` that is on makes each run take 4 s (#1539).
    static let panelRun = [
        "/bin/sh", "-c",
        "cat >> \"$PERCOLATOR_PROJECT_PATH/\(panelEvents)\"; echo >> \"$PERCOLATOR_PROJECT_PATH/\(panelEvents)\"; "
            + "if tail -n 2 \"$PERCOLATOR_PROJECT_PATH/\(panelEvents)\" | grep -q '\"slow\" *: *true'; then sleep 4; fi; "
            + "cat \"$PERCOLATOR_PANEL_DIR/tree.json\"",
    ]
    /// Where `panelRun` logs its events, relative to the project's repo.
    static let panelEvents = ".git/panel-events"
    /// Every verb a fixture panel's clicks may run (#1478): fixtures exercise all of them.
    static let panelCapabilities = ["agent.prompt", "composer.insert", "open.url", "session.create", "session.open", "terminal.run"]

    /// `FixtureSpec.panel` (#1422): the panel's folder under the daemon's home, `panel.json` and `tree.json`.
    static func writePanel(_ panel: FixtureSpec.Panel, home: URL) throws {
        let folder = home.appending(path: "panels/\(panel.name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: [String: Any] = ["panelAPI": 1, "title": panel.title, "run": panelRun, "capabilities": panelCapabilities]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
            .write(to: folder.appending(path: "panel.json"), options: .atomic)
        try Data(panel.tree.utf8).write(to: folder.appending(path: "tree.json"), options: .atomic)
    }

    /// Opens `panel` as a tab of `session`.
    static func openPanel(_ panel: FixtureSpec.Panel, in session: SessionID, _ client: DaemonClient) async throws {
        guard case .panelTab = try await client.request(.panelOpen(PanelOpenParams(sessionID: session, panel: panel.name))) else {
            throw FixtureError.unexpectedResponse("panel.open \(panel.name)")
        }
    }
}
