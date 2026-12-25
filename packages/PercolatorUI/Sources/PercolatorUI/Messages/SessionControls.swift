import Foundation
import PercolatorClient
import PercolatorProtocol

/// Stop and Archive of a session, the same in both apps (#439): when Stop applies, what an Archive came to and the
/// question asked when work still runs. The apps only present what these answer.
public enum SessionControls {
    /// Stop (`session.stop`) applies while an agent of a session that isn't archived has a turn. It only interrupts
    /// turns (terminals keep running): never asked first.
    public static func canStop(_ session: Session) -> Bool {
        session.status != .archived && session.agents.contains { $0.turn != nil }
    }

    /// Which Archive request to send: `ifIdle` first, unasked (#836); `stopWork` after the running-work question;
    /// `force` after the uncommitted-changes one (`ArchiveRefusal`).
    public enum ArchiveStep: Equatable, Sendable {
        case ifIdle, stopWork, force
    }

    /// What an Archive came to.
    public enum ArchiveOutcome: Equatable, Sendable {
        case archived
        /// `workRunning` (only after `ifIdle`): ask (`runningWorkTitle`/`runningWorkMessage`), then `stopWork`.
        case workRunning
        /// Uncommitted changes (or an unmerged branch): ask with the refusal's wording, then `force`.
        case refused(ArchiveRefusal)
        /// Any other refusal, as alert text.
        case failed(String)
    }

    @MainActor
    public static func archive(_ session: Session, step: ArchiveStep, store: DaemonStore) async -> ArchiveOutcome {
        do {
            _ = try await store.archiveSession(session.id, force: step == .force, ifIdle: step == .ifIdle, stopWork: step == .stopWork)
            return .archived
        } catch {
            if (error as? ProtocolError)?.code == .workRunning { return .workRunning }
            if let refusal = ArchiveRefusal(error, session: session) { return .refused(refusal) }
            return .failed(ErrorMessage.text(for: error))
        }
    }

    public static var runningWorkTitle: String { String(localized: "Archive this session?", bundle: #bundle) }

    public static func runningWorkMessage(_ session: Session) -> String {
        String(localized: "\(session.name) is still running something. Archiving stops its agent and terminals.", bundle: #bundle)
    }
}

/// Remove Project after its confirmation (#242, #439), the same in both apps: forces only the work the dialog named;
/// work that started meanwhile (`sessionBusy`) asks again with fresh counts and `afterBusy` (that dialog always forces).
public enum RemoveProjectFlow {
    public enum Outcome: Equatable, Sendable {
        /// Removed; `kept` = owned worktrees left on disk, for the alert (nil when none).
        case removed(kept: RemoveProjectKept?)
        /// Work started after the dialog opened: ask this one.
        case askAgain(RemoveProjectConfirmation)
        /// The project was already gone (a second submit, another client): nothing sent or nothing left to do.
        case gone
        /// Any other refusal, as alert text.
        case failed(String)
    }

    @MainActor
    public static func remove(_ confirmation: RemoveProjectConfirmation, removeWorktrees: Bool, store: DaemonStore) async -> Outcome {
        guard let project = store.projects.first(where: { $0.id == confirmation.projectID }) else { return .gone }
        // Forcing would also stop what started while the dialog was open: then the daemon refuses, and this asks again.
        let now = RemoveProjectConfirmation(project: project, sessions: store.sessions, queue: store.mergeQueue(of: project.id))
        let force = confirmation.afterBusy || (confirmation.force && confirmation.covers(now))
        do {
            let removal = try await store.removeProject(confirmation.projectID, removeWorktrees: removeWorktrees, force: force)
            let kept = removal.keptWorktrees.isEmpty
                ? nil : RemoveProjectKept(projectName: confirmation.projectName, worktrees: removal.keptWorktrees)
            return .removed(kept: kept)
        } catch let error as ProtocolError where error.code == .sessionBusy {
            guard let project = store.projects.first(where: { $0.id == confirmation.projectID }) else { return .gone }
            return .askAgain(RemoveProjectConfirmation(project: project, sessions: store.sessions, queue: store.mergeQueue(of: project.id), afterBusy: true))
        } catch {
            return .failed(ErrorMessage.text(for: error))
        }
    }
}
