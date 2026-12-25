import Foundation
import PercolatorProtocol

/// What Remove Project asks before removing a project (#242), from the project and the store's sessions now. Pure, so
/// the wording is tested. Counts read as `RunningWorkMessage.subject`.
public struct RemoveProjectConfirmation: Identifiable, Equatable, Sendable {
    public let projectID: ProjectID
    public let projectName: String
    /// Running terminals, working agents and background tasks in the project's sessions that aren't archived
    /// (`LiveWork.count(in:)`).
    public let liveWork: LiveWork
    /// Its sessions' work in the merge queue (#1592), which won't land.
    public let queuedLandings: Int
    /// Any session of the project (archived ones too) records a worktree Percolator made: Remove and Delete Worktrees.
    public let hasOwnedWorktrees: Bool
    /// Asked again after the daemon refused the removal `sessionBusy`: work started that the mirror may not show yet
    /// (the daemon also counts an agent its runner has busy before the turn reaches clients), so it always forces.
    public let afterBusy: Bool

    public var id: ProjectID { projectID }

    public init(project: Project, sessions: [Session], queue: ProjectMergeQueue? = nil, afterBusy: Bool = false) {
        let own = sessions.filter { $0.projectID == project.id }
        projectID = project.id
        projectName = project.name
        liveWork = LiveWork.count(in: own)
        hasOwnedWorktrees = own.contains { session in
            if case .worktree(_, _, _, true) = session.workspace { true } else { false }
        }
        queuedLandings = queue?.entries.count ?? 0
        self.afterBusy = afterBusy
    }

    /// The request's `force`: the dialog named the work that stops (counts, or after `sessionBusy` that work started).
    public var force: Bool { afterBusy || !liveWork.isIdle || queuedLandings > 0 }

    /// Nothing runs or waits now (`now`) that this dialog didn't name.
    func covers(_ now: RemoveProjectConfirmation) -> Bool {
        now.liveWork.runningTerminals <= liveWork.runningTerminals && now.liveWork.busyAgents <= liveWork.busyAgents
            && now.liveWork.backgroundTasks <= liveWork.backgroundTasks && now.queuedLandings <= queuedLandings
    }

    public var title: String { String(localized: "Remove “\(projectName)” from Percolator?", bundle: #bundle) }

    public var message: String {
        let tail = String(localized: "Archived history is deleted. The folder stays on disk.", bundle: #bundle)
        let named = [runningSentence, queuedSentence].compactMap(\.self)
        let started = named.isEmpty && afterBusy ? [String(localized: "Work started in this project and will stop.", bundle: #bundle)] : []
        return (named + started + [tail]).joined(separator: " ")
    }

    /// Words of its own: `RunningWorkMessage` counts what runs.
    private var queuedSentence: String? {
        switch queuedLandings {
        case 0: nil
        case 1: String(localized: "1 submission is in the merge queue and won't land.", bundle: #bundle)
        default: String(localized: "\(queuedLandings) submissions are in the merge queue and won't land.", bundle: #bundle)
        }
    }

    private var runningSentence: String? {
        guard !liveWork.isIdle else { return nil }
        let subject = RunningWorkMessage.subject(liveWork)
        return liveWork.runningTerminals + liveWork.busyAgents + liveWork.backgroundTasks == 1
            ? String(localized: "\(subject) is running and will stop.", bundle: #bundle)
            : String(localized: "\(subject) are running and will stop.", bundle: #bundle)
    }
}

/// The alert after a removal that left owned worktrees on disk (`ProjectRemoval.keptWorktrees`).
public struct RemoveProjectKept: Identifiable, Equatable, Sendable {
    public let projectName: String
    public let worktrees: [KeptWorktree]

    public init(projectName: String, worktrees: [KeptWorktree]) {
        self.projectName = projectName
        self.worktrees = worktrees
    }

    public var id: [String] { worktrees.map(\.path) }

    public var title: String {
        worktrees.count == 1
            ? String(localized: "Kept 1 worktree with changes", bundle: #bundle)
            : String(localized: "Kept \(worktrees.count) worktrees with changes", bundle: #bundle)
    }

    public var message: String {
        worktrees.map { kept in
            switch kept.reason {
            case .dirty: String(localized: "\(kept.path) (uncommitted changes)", bundle: #bundle)
            case .unmerged: String(localized: "\(kept.path) (unmerged commits)", bundle: #bundle)
            }
        }
        .joined(separator: "\n")
    }
}
