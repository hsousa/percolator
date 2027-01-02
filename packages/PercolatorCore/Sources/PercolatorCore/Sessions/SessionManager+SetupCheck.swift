import Foundation
import os
import PercolatorProtocol

/// What a worktree setup's command did.
enum SetupOutcome: Sendable {
    /// That command, which may not be the one that failed.
    case worked(String)
    case failed(ProjectSetupFailure)
}

/// Saying when a project's setup fails or is out of date (#1731): `Project.setup`'s `change`, `failure` and `missing`, from the
/// project folder only (a change in a worktree says nothing).
extension SessionManager {
    /// Most `worktrees.setup.copy` entries looked at, and files remembered of each.
    private static let maxCheckedCopies = 50
    private static let maxRememberedCopies = 5

    /// Compares `id`'s folder with what its setup relied on, and takes in `outcome`. One at a time per project, in call order.
    func checkSetup(_ id: ProjectID, outcome: SetupOutcome? = nil) async {
        await inSetupOrder(id) { await $0.compareSetup(id, outcome: outcome) }
    }

    /// Every project, in the background after the start: the folder may have changed while the daemon was down.
    func checkAllSetups() async {
        for project in await store.projects {
            guard !shuttingDown, !Task.isCancelled else { return }
            await checkSetup(project.id)
        }
    }

    private func inSetupOrder(_ id: ProjectID, _ work: @escaping @Sendable (isolated SessionManager) async -> Void) async {
        let before = setupChecks[id]
        let task = Task {
            await before?.value
            await work(self)
        }
        setupChecks[id] = task
        await task.value
        if setupChecks[id] == task { setupChecks[id] = nil }
    }

    private func compareSetup(_ id: ProjectID, outcome: SetupOutcome?) async {
        guard !shuttingDown, !removingProjects.contains(id), let project = await store.project(id), project.isGitRepository else { return }
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        // A folder that isn't there (an ejected disk) says nothing about its files.
        guard await BlockingIO.runToCompletion({ ProjectSetupFiles.read(".", in: root, comparesContent: false) }) == .present("folder") else { return }
        let read = await configs.layers(for: project)
        // A file that can't be read (half saved, conflict markers) may hold the setup: what is known of it stays.
        let isReadable = !read.layers.unreadable
        let setup = read.config.worktreeSetup
        let record = project.setupRecord ?? ProjectSetupRecord()
        // Before reading: what changes from here on is checked again.
        setupPaths.set(id, paths: (record.files ?? []).map(\.path) + record.copied.values.joined(), root: root)
        var copied = record.copied, missing = project.setup?.missing ?? []
        if isReadable { (copied, missing) = await checkCopies(setup.copy, before: copied, missing: missing, root: root) }
        var change = isReadable ? nil : project.setup?.change
        // With every setting gone there is no setup left to be out of date.
        if let files = record.files, project.settings?.isConfigured == true {
            change = ProjectSetupFiles.change(from: files, to: await BlockingIO.runToCompletion { ProjectSetupFiles.current(files, in: root) })
        }
        setupPaths.set(id, paths: (record.files ?? []).map(\.path) + copied.values.joined(), root: root)
        var failure = switch outcome {
        case .worked(let command): project.setup?.failure?.command == command ? nil : project.setup?.failure
        case .failed(let failure): failure
        case nil: project.setup?.failure
        }
        // Of a command that is gone, or replaced by one that runs: it says nothing about the setup as it is.
        if isReadable, let failed = failure, failed.command != setup.command, !setup.commandAwaitsTrust { failure = nil }
        do {
            _ = try await store.updateProject(id) { [change, failure, copied, missing] in
                var record = $0.setupRecord ?? ProjectSetupRecord()
                record.copied = copied
                var setup = $0.setup ?? ProjectSetup()
                setup.change = change
                setup.failure = failure
                setup.missing = missing.isEmpty ? nil : Array(missing.prefix(ProjectSetup.maxMissing))
                if $0.setup != nil || setup != ProjectSetup() { $0.setup = setup }
                // All is well: the same trouble later is news to the chat again.
                if setup.openChange == nil, setup.failure == nil, setup.missing == nil { record.told = nil }
                if $0.setupRecord != nil || record != ProjectSetupRecord() { $0.setupRecord = record }
            }
        } catch {
            Self.logger.error("Couldn't save \(project.name, privacy: .public)'s setup state: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Per copy entry, the files it matches, and the ones gone: an entry that matches nothing though files it matched before are
    /// no longer there. One that never matched is no one's loss (an optional file a shared config names).
    private func checkCopies(
        _ globs: [String], before: [String: [String]], missing known: [String], root: URL
    ) async -> (copied: [String: [String]], missing: [String]) {
        var copied: [String: [String]] = [:], missing: [String] = []
        for glob in globs.prefix(Self.maxCheckedCopies) where WorktreeSetupFiles.refusal(of: glob) == nil {
            let seen = before[glob]
            do {
                let files = try await worktrees.ignoredFiles(repository: root, globs: [glob])
                if !files.isEmpty {
                    copied[glob] = Array(files.prefix(Self.maxRememberedCopies))
                } else if let seen {
                    copied[glob] = seen
                    // There but not ignored any more (git tracks it now): worktrees get it another way, or the person sees to it.
                    if await BlockingIO.runToCompletion({ !seen.contains { ProjectSetupFiles.exists($0, in: root) } }) { missing += seen }
                }
            } catch {
                // Git can't tell: as before.
                copied[glob] = seen
                missing += (seen ?? []).filter(known.contains)
            }
        }
        return (copied, Set(missing).sorted())
    }

    /// What a shell exits with when its command was stopped by SIGHUP, SIGINT (Ctrl-C) or SIGTERM.
    private static let stoppedCodes: Set<Int32> = [128 + SIGHUP, 128 + SIGINT, 128 + SIGTERM]

    /// `run`'s command ended with `code` (nil: closed or stopped, which says nothing).
    func noteSetupRun(_ run: SetupRun, code: Int32?) async {
        guard let code, !Self.stoppedCodes.contains(code), let command = run.command else { return }
        if code == 0 { return await checkSetup(run.project, outcome: .worked(command)) }
        // Setup in an older worktree, or of older work, says little about new ones.
        guard run.isNewWorktree else { return }
        let name = await store.session(run.session.id)?.name ?? run.session.name
        await checkSetup(run.project, outcome: .failed(ProjectSetupFailure(command: command, session: name, exitCode: Int(code))))
    }

    // MARK: Settled

    /// `project.dismissSetupChange`: that change is mentioned no more, on any device.
    public func dismissSetupChange(_ params: DismissSetupChangeParams) async throws -> Project {
        guard await store.project(params.projectID) != nil else { throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)") }
        try await updateSetup(params.projectID) { setup, _ in
            if setup.change?.id == params.change { setup.dismissedChange = params.change }
        }
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        return project
    }

    /// `project.recordSetup` (the setup chat's tool): from now on the folder is compared with these files as they are now. Without
    /// any, the person kept the setup: the change the chat was told about is dismissed.
    func recordSetup(_ params: RecordSetupParams, agent: AgentID) async throws {
        guard let project = await store.projects.first(where: { $0.workspaceSessionID == params.sessionID }), project.setup?.agentID == agent else {
            throw ProtocolError(code: .permissionDenied, message: "Only the project's setup chat says what its setup relies on")
        }
        guard project.setup?.answered == true else { throw ProtocolError(code: .personRequired, message: RequestHandler.unansweredSetup) }
        guard params.files != nil || params.toolFiles != nil else {
            if let shown = project.setup?.openChange, shown.id != project.setupRecord?.reviewing {
                throw ProtocolError(code: .invalidRequest, message: Self.unreviewedChange)
            }
            return try await updateSetup(project.id) { setup, record in
                if let kept = record.reviewing { setup.dismissedChange = kept }
            }
        }
        let files = try Self.recordedFiles(params)
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let (now, unreadable) = await BlockingIO.runToCompletion {
            let unreadable = files.first { ProjectSetupFiles.read($0.path, in: root, comparesContent: $0.comparesContent) == .unreadable }
            return (ProjectSetupFiles.current(files, in: root), unreadable)
        }
        // Kept as if it weren't there, it would count as added once it can be read.
        if let unreadable {
            throw ProtocolError(code: .invalidRequest, message: "\"\(unreadable.path)\" can't be read, so it can't be compared: leave it out")
        }
        try await updateSetup(project.id) { setup, record in
            record.files = now
            // Said of the files as they were before.
            record.reviewing = nil
            setup.dismissedChange = nil
        }
        await checkSetup(project.id)
    }

    private static let unreviewedChange = """
        Nothing was kept: the change the project's Overview shows now isn't the one this chat was given. The person can dismiss it there, or \
        choose Review Setup… to go through it here.
        """

    private static func recordedFiles(_ params: RecordSetupParams) throws -> [ProjectSetupRecord.File] {
        var files: [String: Bool] = [:]
        for (list, comparesContent) in [(params.files ?? [], false), (params.toolFiles ?? [], true)] {
            guard list.count <= RecordSetupParams.maxFiles else {
                throw ProtocolError(code: .invalidRequest, message: "At most \(RecordSetupParams.maxFiles) files")
            }
            for entry in list {
                if let reason = WorktreeSetupFiles.refusal(of: entry) {
                    throw ProtocolError(code: .invalidRequest, message: "\"\(entry.prefix(200))\" can't be compared: \(reason)")
                }
                guard entry.utf8.count <= RecordSetupParams.maxPathBytes else {
                    throw ProtocolError(code: .invalidRequest, message: "A path is longer than \(RecordSetupParams.maxPathBytes) bytes")
                }
                let path = entry.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
                // Percolator's own files change with every setting saved.
                guard path != ConfigLoader.repositoryFileName, path != ConfigLoader.localFileName else { continue }
                files[path] = comparesContent || files[path] == true
            }
        }
        return files.sorted { $0.key < $1.key }.map { ProjectSetupRecord.File(path: $0.key, comparesContent: $0.value, state: nil) }
    }
}
