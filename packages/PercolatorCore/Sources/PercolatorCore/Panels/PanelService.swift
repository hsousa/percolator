import Foundation
import os
import PercolatorProtocol

/// Runs panel tabs (ADR 0050, #1417): finds each tab's panel (`PanelCatalog`), holds a project panel until the person
/// approves its folder's hash (`Project.trustedPanels`), runs the program (`PanelRunner`) and publishes the tab's
/// `PanelView` (`panel.view` event). One run per tab at a time: a newer one cancels the older (its result is dropped).
/// A failed run keeps the last good tree. A change in a watched panels folder reruns the tabs it may affect.
/// Views live in memory only: a restart starts each tab over on its next `panel.view`.
actor PanelService {
    /// What a run is for; the program reads it as `event.kind`.
    enum Trigger: String, Sendable {
        /// The tab was opened or first viewed.
        case open
        /// The toolbar's values changed (`panel.setState`).
        case state
        /// A file in a panels folder changed, or the person approved the panel.
        case reload
    }

    private struct Entry {
        var view: PanelView
        var task: Task<Void, Never>?
        var generation = 0
        /// The panels folders this tab's panel was looked up in at its last run (watched for changes).
        var roots: Set<String> = []
    }

    private let store: StateStore
    private let catalog: PanelCatalog
    private let runner: PanelRunner
    private let hostID: HostID
    private let watching: any FileWatching
    private let now: @Sendable () -> Date
    private var entries: [PanelTabID: Entry] = [:]
    private var watches: [String: any FileWatchHandle] = [:]
    /// Set by `stop()`: nothing runs or is watched after it.
    private var stopped = false
    private let log = Logger(subsystem: "dev.percolator.daemon", category: "panels")

    init(
        store: StateStore, catalog: PanelCatalog, runner: PanelRunner, hostID: HostID,
        watching: any FileWatching = FSEventsWatching(latency: 0.2, youthRescans: nil), now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.store = store
        self.catalog = catalog
        self.runner = runner
        self.hostID = hostID
        self.watching = watching
        self.now = now
    }

    /// `panel.open`'s check, before the tab is made: `panelNotFound` unless a panel of that name is in the session's scope.
    func requireDefinition(named name: String, in sessionID: SessionID) async throws {
        let (_, _, checkout) = try await place(sessionID)
        let catalog = catalog
        let found = await BlockingIO.runToCompletion { catalog.definition(named: name, checkout: checkout) }
        guard found != nil else { throw Self.notFound(name) }
    }

    /// The tab's current view; the first ask for a tab starts its first run.
    func view(of target: PanelTabTarget) async throws -> PanelView {
        _ = try await store.panelTab(target.tabID, in: target.sessionID)
        if entries[target.tabID] == nil { schedule(target, trigger: .open) }
        return entries[target.tabID]?.view ?? PanelView(sessionID: target.sessionID, tabID: target.tabID)
    }

    /// Reruns the tab now (opened, state changed), superseding a run in flight.
    func rerun(_ target: PanelTabTarget, trigger: Trigger) {
        schedule(target, trigger: trigger)
    }

    /// `panel.trust`: approves the session's project panel `params.panel` at `params.hash`, then reruns its tabs in the
    /// project. Not a project panel `invalidRequest`; a folder that no longer hashes to `params.hash` `panelUntrusted`.
    func trust(_ params: PanelTrustParams) async throws {
        let (session, project, checkout) = try await place(params.sessionID)
        let catalog = catalog
        guard let definition = await BlockingIO.runToCompletion({ catalog.definition(named: params.panel, checkout: checkout) }) else {
            throw Self.notFound(params.panel)
        }
        guard definition.source == .project else {
            throw ProtocolError(code: .invalidRequest, message: "\(params.panel) isn't a project panel: it needs no approval")
        }
        let hash = try? await BlockingIO.run { try PanelFolderHash.hash(of: definition.folder) }
        guard let hash, hash == params.hash else {
            throw ProtocolError(code: .panelUntrusted, message: "\(params.panel) changed since it was shown; review it again")
        }
        do {
            try await store.updateProject(project.id) { [name = params.panel] in
                var approved = $0.trustedPanels ?? [:]
                approved[name] = hash
                $0.trustedPanels = approved
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the approval: \(error.localizedDescription)")
        }
        log.info("Approved project panel \(params.panel, privacy: .public) of \(session.projectID.description, privacy: .public)")
        for session in await store.sessions(in: project.id) {
            for tab in session.panelTabs ?? [] where tab.panel == params.panel && entries[tab.id] != nil {
                schedule(PanelTabTarget(sessionID: session.id, tabID: tab.id), trigger: .reload)
            }
        }
    }

    /// The tabs were closed: their runs stop and their views go.
    func forget(_ tabs: [PanelTabID]) {
        for tab in tabs {
            entries[tab]?.task?.cancel()
            entries[tab] = nil
        }
        releaseUnusedWatches()
    }

    /// The runs and views of tabs in sessions that ended: archived (with their children) or gone.
    func forgetEnded() async {
        var ended: [PanelTabID] = []
        for (id, entry) in entries {
            let session = await store.session(entry.view.sessionID)
            if session == nil || session?.status == .archived { ended.append(id) }
        }
        forget(ended)
    }

    /// The runs and views of every tab in `sessions` (a removed project's).
    func forget(sessions: Set<SessionID>) {
        forget(entries.filter { sessions.contains($0.value.view.sessionID) }.map(\.key))
    }

    /// Reruns every tab in `project` that has run (its panels' approvals changed).
    func rerun(project: ProjectID) async {
        for session in await store.sessions(in: project) {
            for tab in session.panelTabs ?? [] where entries[tab.id] != nil {
                schedule(PanelTabTarget(sessionID: session.id, tabID: tab.id), trigger: .reload)
            }
        }
    }

    /// Stops every run (returning once each program is gone) and watch, and refuses new ones (daemon stop).
    func stop() async {
        stopped = true
        let tasks = entries.values.compactMap(\.task)
        for task in tasks { task.cancel() }
        entries.removeAll()
        for watch in watches.values { watch.stop() }
        watches.removeAll()
        for task in tasks { await task.value }
    }

    // MARK: - Runs

    private func schedule(_ target: PanelTabTarget, trigger: Trigger) {
        guard !stopped else { return }
        var entry = entries[target.tabID] ?? Entry(view: PanelView(sessionID: target.sessionID, tabID: target.tabID))
        entry.task?.cancel()
        entry.generation += 1
        let generation = entry.generation
        entry.task = Task { await self.perform(target, trigger: trigger, generation: generation) }
        entries[target.tabID] = entry
    }

    private func perform(_ target: PanelTabTarget, trigger: Trigger, generation: Int) async {
        let tab: PanelTab
        let place: (Session, Project, URL)
        do {
            tab = try await store.panelTab(target.tabID, in: target.sessionID)
            place = try await self.place(target.sessionID)
        } catch {
            return forget(target.tabID, generation: generation)
        }
        let (session, project, checkout) = place
        let catalog = catalog
        let lookup = await BlockingIO.runToCompletion { () -> (PanelDefinition?, String?) in
            guard let definition = catalog.definition(named: tab.panel, checkout: checkout) else { return (nil, nil) }
            guard definition.source == .project else { return (definition, nil) }
            return (definition, try? PanelFolderHash.hash(of: definition.folder))
        }
        guard isCurrent(target.tabID, generation) else { return }
        watch(roots: catalog.roots(checkout: checkout).map(\.0), for: target.tabID)
        guard let definition = lookup.0 else {
            return await finish(target.tabID, generation, failure: PanelRunFailure(message: "There's no panel named \(tab.panel) here"))
        }
        let manifest: PanelManifest
        switch definition.manifest {
        case .success(let parsed): manifest = parsed
        case .failure(let error): return await finish(target.tabID, generation, failure: PanelRunFailure(message: error.message))
        }
        if definition.source == .project {
            guard let hash = lookup.1 else {
                return await finish(target.tabID, generation, failure: PanelRunFailure(message: "Couldn't read the panel's folder"))
            }
            let approved = project.trustedPanels?[definition.name]
            guard approved == hash else {
                let approval = PanelApproval(panel: definition.name, path: definition.folder.path, hash: hash, changed: approved != nil)
                return await update(target.tabID) { $0.approval = approval; $0.running = false }
            }
        }
        await update(target.tabID) { $0.approval = nil; $0.running = true }
        let context = PanelContext(host: hostID, project: project, session: session, checkout: checkout, branch: Self.branch(of: session))
        let event: JSONValue = .object(["kind": .string(trigger.rawValue)])
        do {
            let tree = try await runner.run(definition, manifest: manifest, event: event, state: tab.state, props: tab.props, context: context)
            guard isCurrent(target.tabID, generation) else { return }
            let at = now()
            await update(target.tabID) { $0.tree = tree; $0.error = nil; $0.updatedAt = at; $0.running = false }
        } catch is CancellationError {
            return
        } catch let failure as PanelRunFailure {
            await finish(target.tabID, generation, failure: failure)
        } catch {
            await finish(target.tabID, generation, failure: PanelRunFailure(message: error.localizedDescription))
        }
    }

    private func finish(_ tab: PanelTabID, _ generation: Int, failure: PanelRunFailure) async {
        guard isCurrent(tab, generation) else { return }
        let error = PanelRunError(message: failure.message, stderr: failure.stderr, exitCode: failure.exitCode, at: now())
        await update(tab) { $0.error = error; $0.running = false; $0.approval = nil }
    }

    private func isCurrent(_ tab: PanelTabID, _ generation: Int) -> Bool {
        !Task.isCancelled && entries[tab]?.generation == generation
    }

    /// Applies `change` to the tab's view and publishes it when it changed.
    /// Published from this actor's turn, so a tab's views go out in the order they were made.
    private func update(_ tab: PanelTabID, _ change: (inout PanelView) -> Void) async {
        guard var entry = entries[tab] else { return }
        let before = entry.view
        change(&entry.view)
        entries[tab] = entry
        if entry.view != before { await store.publishNotice(.panelView(entry.view)) }
    }

    /// The tab is gone (closed, its session archived or removed): its entry and the watches only it needed go.
    private func forget(_ tab: PanelTabID, generation: Int) {
        guard entries[tab]?.generation == generation else { return }
        entries[tab] = nil
        releaseUnusedWatches()
    }

    /// The session (not archived), its project and its checkout.
    private func place(_ sessionID: SessionID) async throws -> (Session, Project, URL) {
        guard let session = await store.session(sessionID) else { throw ProtocolError(code: .notFound, message: "No such session \(sessionID)") }
        guard session.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(session.name) is archived") }
        guard let project = await store.project(session.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(session.projectID)")
        }
        return (session, project, session.workspace(in: project))
    }

    static func branch(of session: Session) -> String? {
        if case .worktree(_, let branch?, _, _) = session.workspace { return branch }
        return session.git?.branch
    }

    static func notFound(_ name: String) -> ProtocolError {
        ProtocolError(code: .panelNotFound, message: "There's no panel named \(name) here")
    }

    // MARK: - Hot reload

    private func watch(roots: [URL], for tab: PanelTabID) {
        guard !stopped else { return }
        let paths = Set(roots.map(\.path).filter { PanelCatalog.isRealDirectory(URL(fileURLWithPath: $0)) })
        entries[tab]?.roots = paths
        for path in paths where watches[path] == nil {
            watches[path] = watching.watch(
                URL(fileURLWithPath: path, isDirectory: true), isRelevant: { _ in true },
                onChange: { [weak self] in Task { await self?.folderChanged(path) } })
        }
        releaseUnusedWatches()
    }

    /// Something under the panels folder `root` changed: every tab looked up there runs again.
    func folderChanged(_ root: String) {
        let targets = entries.compactMap { id, entry in
            entry.roots.contains(root) ? PanelTabTarget(sessionID: entry.view.sessionID, tabID: id) : nil
        }
        for target in targets { schedule(target, trigger: .reload) }
    }

    private func releaseUnusedWatches() {
        let used = Set(entries.values.flatMap(\.roots))
        for (path, watch) in watches where !used.contains(path) {
            watch.stop()
            watches[path] = nil
        }
    }

    /// The watched panels folders (tests).
    var watchedRoots: Set<String> { Set(watches.keys) }
}
