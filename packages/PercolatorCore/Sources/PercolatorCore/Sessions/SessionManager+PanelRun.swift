import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `terminal.run` from a person's click in panel tab `tab` (#1425): the command in the session's terminal of that tab and
    /// name (rerun once exited), else a new terminal, placed in the layout when it isn't shown. `cwd` is relative to the
    /// session's workspace, or absolute. With `closeOnSuccess` the terminal closes when this run exits 0 (decided at its
    /// exit, `TerminalSupervisor.recordExit`). Under the
    /// session's terminal guard, like `openTerminal`.
    func runPanelTerminal(_ run: PanelTerminalRun, tab: PanelTabID, in sessionID: SessionID) async throws -> TerminalSupervisor.PanelRun {
        guard let session = await store.session(sessionID), await store.project(session.projectID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such session \(sessionID)")
        }
        try await beginTerminalWork(on: session.id)
        defer { endTerminalWork(on: session.id) }
        guard let current = await store.session(session.id), let project = await store.project(current.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(sessionID)")
        }
        guard current.status != .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        }
        let root = current.workspace(in: project)
        let directory = run.cwd.map { Self.panelRunDirectory($0, in: root) } ?? root
        let link = PanelRunLink(tabID: tab, name: run.terminal ?? run.command, closeOnSuccess: run.closeOnSuccess ? true : nil)
        let outcome = try await terminals.runForPanel(
            run.command, name: run.terminal ?? Self.panelRunName(run.command), link: link, in: directory, session: current, project: project)
        guard case .started(let info) = outcome else { return outcome }
        await placeTab(.terminal(info.id), in: current.id)
        return outcome
    }

    /// `cwd` against the workspace root: absolute as written, else under the root. Not confined: the command can `cd`
    /// anywhere, so a check here would guard nothing.
    static func panelRunDirectory(_ cwd: String, in root: URL) -> URL {
        let url = cwd.hasPrefix("/") ? URL(fileURLWithPath: cwd, isDirectory: true) : root.appending(path: cwd, directoryHint: .isDirectory)
        return url.standardizedFileURL
    }

    /// A run terminal named by its command: the first line, cut to a tab title's length.
    static func panelRunName(_ command: String) -> String {
        let line = command.split(whereSeparator: \.isNewline).first.map(String.init) ?? command
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Run" }
        return trimmed.count > PanelTerminalRun.maxNameLength ? String(trimmed.prefix(PanelTerminalRun.maxNameLength - 1)) + "…" : trimmed
    }
}
