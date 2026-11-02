import Foundation
import os
import PercolatorProtocol

/// A project's home session (`Project.homeSessionID`): a `.root` session the daemon keeps, named after the project.
extension SessionManager {
    private static let homeLogger = Logger(subsystem: "dev.percolator.daemon", category: "sessions")

    /// The project's home session: the stored one while it is live, else the oldest live root session, else a new root
    /// session named after the project. Idempotent; concurrent calls share one run.
    @discardableResult
    public func ensureHome(_ projectID: ProjectID) async throws -> Session {
        guard !removingProjects.contains(projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(projectID)")
        }
        // Check, then store the task, before any await: the actor can interleave a second call at the first suspension.
        if let running = homeTasks[projectID] { return try await running.value }
        let task = Task { [self] in
            defer { homeTasks[projectID] = nil }
            if let hook = beforeHomeResolve { await hook(projectID) }
            return try await resolveHome(projectID)
        }
        homeTasks[projectID] = task
        return try await task.value
    }

    func setBeforeHomeResolveForTesting(_ hook: (@Sendable (ProjectID) async -> Void)?) { beforeHomeResolve = hook }

    /// Gives every project a home session (backfill after an upgrade or a lost session). Failures are logged, never thrown.
    public func ensureHomes() async {
        for project in await store.snapshot.projects {
            await ensureHomeKeepingProject(project.id)
        }
    }

    /// `ensureHome` for a project that must stay if its home can't be made (say its default account is gone): the
    /// failure is logged and the next start backfills it.
    func ensureHomeKeepingProject(_ projectID: ProjectID) async {
        do {
            try await ensureHome(projectID)
        } catch {
            Self.homeLogger.error("Couldn't give \(projectID, privacy: .public) a home session: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A project whose home couldn't be made (its default account was unavailable, say) gets one once that is fixed;
    /// `project` as stored after, or unchanged when it has a home or the home still can't be made.
    func withHome(_ project: Project) async -> Project {
        guard project.homeSessionID == nil else { return project }
        await ensureHomeKeepingProject(project.id)
        return await store.project(project.id) ?? project
    }

    /// A home session is never archived (an already archived one is handled by the caller's early return). Reads the
    /// project when called (under the session's operation guard), so a home adopted since the caller's read still counts.
    func refuseHomeArchive(_ session: Session) async throws {
        guard let project = await store.project(session.projectID), project.homeSessionID == session.id else { return }
        throw ProtocolError(code: .invalidRequest, message: "\(session.name) is \(project.name)'s home session; it can't be archived.")
    }

    private func resolveHome(_ projectID: ProjectID) async throws -> Session {
        guard let project = await store.project(projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(projectID)")
        }
        if let id = project.homeSessionID, let current = await store.session(id), current.projectID == projectID, current.status != .archived {
            return try await layOutHome(try await nameHome(current, of: projectID))
        }
        // `sessions(in:)` is sorted by creation time; ties fall to the id.
        let roots = await store.sessions(in: projectID)
            .filter { $0.status != .archived && $0.workspace == .root }
            .sorted { ($0.createdAt, $0.id.description) < ($1.createdAt, $1.id.description) }
        var home: Session
        if let oldest = roots.first {
            home = oldest
        } else {
            // Created laid out: its first `session.upserted` already leads with the Home tab.
            home = try await createSession(
                SessionCreateParams(projectID: projectID, name: project.name, workspace: .root), requiringAvailableProvider: false,
                asHome: true
            ).session
        }
        // Laid out before the project names it, so a client learning it is the home already sees its Home tab.
        // A failed `updateProject` below leaves a stored `.home` on a session that isn't (yet) the home; the next start
        // adopts the same oldest root again.
        home = try await layOutHome(home)
        let homeID = home.id
        do {
            _ = try await store.updateProject(projectID) { $0.homeSessionID = homeID }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's home session: \(error.localizedDescription)")
        }
        return try await nameHome(home, of: projectID)
    }

    /// A home nobody has arranged yet gets its default layout stored, Home tab first (`SessionLayout.default(for:isHome:)`;
    /// clients can't tell a home from its `Session`). A stored layout, with or without `.home`, is the person's: kept.
    private func layOutHome(_ home: Session) async throws -> Session {
        guard home.layout == nil else { return home }
        do {
            return try await store.updateSession(home.id) {
                if $0.layout == nil { $0.layout = .default(for: $0, isHome: true) }
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the session: \(error.localizedDescription)")
        }
    }

    /// The home carries the project's name, read from the store when written: a rename can land while `resolveHome`
    /// is suspended, and writing the name it read at the start would undo it.
    func nameHome(_ home: Session, of projectID: ProjectID) async throws -> Session {
        guard let name = await store.project(projectID)?.name, home.name != name else { return home }
        do {
            return try await store.updateSession(home.id) { $0.name = name }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the session: \(error.localizedDescription)")
        }
    }
}
