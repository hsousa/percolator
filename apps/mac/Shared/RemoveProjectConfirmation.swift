import PercolatorProtocol

/// What Remove Project asks before removing a project (#242), from the project and the store's sessions now. Pure, so
/// the wording is tested. Plurals are the String Catalog's (`Localizable.xcstrings`), shared with `RunningWorkMessage`.
struct RemoveProjectConfirmation: Identifiable, Equatable {
    let projectID: ProjectID
    let projectName: String
    /// Running terminals and working agents in the project's sessions that aren't archived (`LiveWork.count(in:)`).
    let liveWork: LiveWork
    /// Any session of the project (archived ones too) records a worktree Percolator made: Remove and Delete Worktrees.
    let hasOwnedWorktrees: Bool
    /// Asked again after the daemon refused the removal `sessionBusy`: work started that the mirror may not show yet
    /// (the daemon also counts an agent its runner has busy before the turn reaches clients), so it always forces.
    let afterBusy: Bool

    var id: ProjectID { projectID }

    init(project: Project, sessions: [Session], afterBusy: Bool = false) {
        let own = sessions.filter { $0.projectID == project.id }
        projectID = project.id
        projectName = project.name
        liveWork = LiveWork.count(in: own)
        hasOwnedWorktrees = own.contains { session in
            if case .worktree(_, _, _, true) = session.workspace { true } else { false }
        }
        self.afterBusy = afterBusy
    }

    /// The request's `force`: the dialog named the work that stops (counts, or after `sessionBusy` that work started).
    var force: Bool { afterBusy || liveWork.runningTerminals > 0 || liveWork.busyAgents > 0 }

    var title: String { String(localized: "Remove “\(projectName)” from Percolator?") }

    var message: String {
        let tail = String(localized: "Archived history is deleted. The folder stays on disk.")
        guard let running = runningSentence ?? (afterBusy ? String(localized: "Work started in this project and will stop.") : nil)
        else { return tail }
        return running + " " + tail
    }

    private var runningSentence: String? {
        let terminals = liveWork.runningTerminals
        let agents = liveWork.busyAgents
        guard terminals > 0 || agents > 0 else { return nil }
        var parts: [String] = []
        if terminals > 0 { parts.append(String(localized: "\(terminals) terminals")) }
        if agents > 0 { parts.append(String(localized: "\(agents) agents")) }
        let subject = parts.joined(separator: String(localized: " and "))
        return terminals + agents == 1
            ? String(localized: "\(subject) is running and will stop.")
            : String(localized: "\(subject) are running and will stop.")
    }
}

/// The alert after a removal that left owned worktrees on disk (`ProjectRemoval.keptWorktrees`).
struct RemoveProjectKept: Identifiable, Equatable {
    let projectName: String
    let worktrees: [KeptWorktree]

    var id: [String] { worktrees.map(\.path) }

    var title: String { String(localized: "Kept \(worktrees.count) worktrees with changes") }

    var message: String {
        worktrees.map { kept in
            switch kept.reason {
            case .dirty: String(localized: "\(kept.path) (uncommitted changes)")
            case .unmerged: String(localized: "\(kept.path) (unmerged commits)")
            }
        }
        .joined(separator: "\n")
    }
}
