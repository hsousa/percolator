import Foundation
import os
import PercolatorProtocol

/// Worktree setup and teardown (#1374, ADR 0047): `worktrees.setup` after a worktree is checked out (copy, link, then the
/// command in a Setup terminal), `session.runSetup` to do it again, `worktrees.teardown` before an archive removes or
/// releases the worktree.
extension SessionManager {
    /// A started setup: the Setup terminal, whether it runs the configured command, and whether it printed notices.
    struct SetupRun: Sendable {
        let terminal: TerminalID
        /// The command it runs, if any.
        let command: String?
        let hasNotices: Bool
        let session: Session
        let project: ProjectID
        /// Made for new work, as the next one will be: not set up again, nor a checkout of earlier work.
        let isNewWorktree: Bool
        var runsCommand: Bool { command != nil }
    }

    /// Most files one `copy` brings over; a larger match copies nothing (a glob that caught a build folder).
    static let maxSetupCopies = 10_000

    /// The environment a setup or teardown command gets on top of a terminal's.
    static func setupEnvironment(session: Session, project: Project) -> [String: String] {
        var branch = ""
        if case let .worktree(_, name, _, _) = session.workspace { branch = name ?? "" }
        return [
            "PERCOLATOR_ROOT_PATH": project.path,
            "PERCOLATOR_WORKTREE_PATH": session.workspace(in: project).path,
            "PERCOLATOR_BRANCH": branch,
            "PERCOLATOR_SESSION_ID": session.id.description,
        ]
    }

    /// Copies, links, runs `checkoutReady`, then opens the Setup terminal when there is a command to run or something to say. Nil when the
    /// session isn't in a worktree of a git project, nothing is configured, or the terminal couldn't open (logged). Never
    /// throws: a create goes on without setup.
    func startWorktreeSetup(_ session: Session, project: Project, config: ResolvedConfig, isNewWorktree: Bool) async -> SetupRun? {
        let setup = config.worktreeSetup
        guard project.isGitRepository, case .worktree = session.workspace else { return nil }
        let notices = setup.isEmpty ? [] : await copyAndLink(setup, session: session, project: project)
        // What it copied is known from here on, and what is gone is said (#1731).
        if !setup.copy.isEmpty { Task { await self.checkSetup(project.id) } }
        await checkoutReady?(session, project)
        guard setup.command != nil || !notices.isEmpty else { return nil }
        do {
            let info = try await terminals.openSetup(
                command: setup.command, notices: notices, extraEnvironment: Self.setupEnvironment(session: session, project: project),
                session: session, project: project
            )
            await placeTab(.terminal(info.id), in: session.id)
            return SetupRun(
                terminal: info.id, command: setup.command, hasNotices: !notices.isEmpty, session: session, project: project.id, isNewWorktree: isNewWorktree)
        } catch {
            Self.logger.error("Couldn't open the Setup terminal of \(session.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// `worktrees.setup`'s `copy` and `link`; what the Setup terminal has to say about them and about a withheld command.
    func copyAndLink(_ setup: ResolvedWorktreeSetup, session: Session, project: Project) async -> [String] {
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let worktree = session.workspace(in: project)
        var notices: [String] = []
        if !setup.copy.isEmpty {
            var globs: [String] = []
            for glob in setup.copy {
                if let reason = WorktreeSetupFiles.refusal(of: glob) { notices.append("Not copied: \(glob) (\(reason))") } else { globs.append(glob) }
            }
            do {
                let files = try await worktrees.ignoredFiles(repository: root, globs: globs)
                if files.count > Self.maxSetupCopies {
                    notices.append("Nothing copied: worktrees.setup.copy matches \(files.count) files, more than \(Self.maxSetupCopies)")
                } else if !files.isEmpty {
                    notices += await BlockingIO.runToCompletion { WorktreeSetupFiles.copy(files, from: root, to: worktree) }
                }
            } catch {
                notices.append("Nothing copied: couldn't list the project's ignored files (\(error))")
            }
        }
        if !setup.link.isEmpty {
            let entries = setup.link
            notices += await BlockingIO.runToCompletion { WorktreeSetupFiles.link(entries, from: root, to: worktree) }
        }
        if setup.withheldCommand {
            notices.append(
                "Setup command skipped: the project's config changed or isn't trusted yet. Approve it in the project's settings, then run Setup Again."
            )
        }
        return notices
    }

    /// Setup after a checkout that holds no first prompt (fork into a new worktree, unarchive into a released slot): started,
    /// and its terminal closed on success in the background.
    func setUpCheckout(_ session: Session) async {
        guard let project = await store.project(session.projectID),
              let run = await startWorktreeSetup(session, project: project, config: await configs.config(for: project), isNewWorktree: false) else { return }
        Task { _ = await self.finishWorktreeSetup(run) }
    }

    /// Waits for `run`'s command; true when it exited 0. A clean run without notices closes its terminal.
    func finishWorktreeSetup(_ run: SetupRun) async -> Bool {
        guard run.runsCommand else { return false }
        let code = await terminals.waitForExit(run.terminal)
        Task { await self.noteSetupRun(run, code: code) }
        guard code == 0 else { return false }
        if !run.hasNotices { try? await terminals.close(run.terminal) }
        return true
    }

    /// Puts `surface` in the session's layout where `openingRegion` says when the layout doesn't show it yet.
    func placeTab(_ surface: Surface, in id: SessionID) async {
        guard let session = await store.session(id) else { return }
        let layout = session.effectiveLayout
        guard layout.region(of: surface) == nil else { return }
        _ = try? await store.applyLayout(.openTab(surface, in: layout.openingRegion(for: surface), at: nil), to: id)
    }

    static func isRunningSetup(_ terminal: TerminalInfo) -> Bool {
        terminal.name == TerminalSupervisor.setupTerminalName && terminal.preset == nil && terminal.command != nil && terminal.state == .running
    }

    /// `session.runSetup`: setup again in a worktree session (copy and link keep what exists; a new Setup terminal), its
    /// tab revealed. `invalidRequest` outside a worktree, for an archived session, or with nothing configured.
    public func runSetup(_ target: SessionTarget) async throws -> Session {
        guard let session = await store.session(target.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(target.sessionID)")
        }
        try await beginTerminalWork(on: session.id)
        defer { endTerminalWork(on: session.id) }
        guard let current = await store.session(session.id), let project = await store.project(current.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(target.sessionID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        guard project.isGitRepository, case .worktree = current.workspace else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) isn't in a worktree")
        }
        let config = await configs.config(for: project)
        guard !config.worktreeSetup.isEmpty else {
            throw ProtocolError(code: .invalidRequest, message: "\(project.name) has no worktree setup")
        }
        // A setup command still running (the create's, or an earlier run's) is shown, never started twice in one worktree.
        if let running = current.terminals.first(where: Self.isRunningSetup) {
            return (try? await store.revealTab(.terminal(running.id), in: current.id)) ?? current
        }
        // Nil: copy/link done with nothing to show (or the terminal couldn't open, logged).
        guard let run = await startWorktreeSetup(current, project: project, config: config, isNewWorktree: false) else {
            return await store.session(current.id) ?? current
        }
        Task { _ = await self.finishWorktreeSetup(run) }
        if let revealed = try? await store.revealTab(.terminal(run.terminal), in: current.id) { return revealed }
        return await store.session(current.id) ?? current
    }

    /// `worktrees.teardown.command`, hidden in the worktree before archive removes or releases it. Never throws: a failure
    /// or timeout is logged and the archive goes on.
    func runWorktreeTeardown(_ session: Session, project: Project) async {
        guard case .worktree = session.workspace, let command = await configs.config(for: project).worktreeSetup.teardownCommand else { return }
        let launch = await terminals.hiddenLaunch(
            command: command, extraEnvironment: Self.setupEnvironment(session: session, project: project), session: session, project: project
        )
        do {
            let result = try await teardownRunner.run(
                launch.executable, arguments: launch.arguments, currentDirectory: launch.directory, environment: launch.environment,
                timeout: teardownTimeout
            )
            if result.status != 0 {
                Self.logger.error("Teardown of \(session.id, privacy: .public) exited \(result.status, privacy: .public)")
            }
        } catch {
            Self.logger.error("Teardown of \(session.id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
    }
}
