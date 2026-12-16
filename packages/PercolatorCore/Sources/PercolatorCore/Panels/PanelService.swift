import Foundation
import os
import PercolatorProtocol

/// Runs panel tabs (ADR 0050, #1417): finds each tab's panel (`PanelCatalog`), holds a project panel until the person
/// approves its folder's hash (`Project.trustedPanels`), runs the program (`PanelRunner`) and publishes the tab's
/// `PanelView` (`panel.view` event). One run per tab at a time: a newer one cancels the older (its result is dropped).
/// A failed run keeps the last good tree. A change in a watched panels folder reruns the tabs it may affect.
/// Background refreshes (#1418: the manifest's `refresh` timer, watched paths, session events) are timed by
/// `PanelRefreshScheduler`; one arriving while a run is in flight reruns once that run is over (`dirty`), never cancels it.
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
        /// The panel's own `refresh`: its timer, a watched path or a session event (#1418).
        case refresh
    }

    private struct Entry {
        var view: PanelView
        var task: Task<Void, Never>?
        var generation = 0
        /// The panels folders this tab's panel was looked up in at its last run (watched for changes).
        var roots: Set<String> = []
        /// A run of this tab hasn't answered yet.
        var inFlight = false
        /// A background refresh came while a run was in flight: one more run once it is over.
        var dirty = false
        /// The panel's name and `refresh` at its last run that got as far as running the program.
        var panel: String?
        var refresh: PanelRefreshSpec?
        /// The watch on the manifest's `refresh.watch` paths, and what it covers (canonical checkout + paths).
        var pathWatch: (any FileWatchHandle)?
        var pathWatchKey: [String] = []
    }

    private let store: StateStore
    private let catalog: PanelCatalog
    private let runner: PanelRunner
    private let hostID: HostID
    private let watching: any FileWatching
    private let now: @Sendable () -> Date
    private let scheduler: PanelRefreshScheduler
    private var entries: [PanelTabID: Entry] = [:]
    /// `HostSettings.panelRefresh`: the host's mode per panel name, over the manifest's `refresh.hidden`.
    private var overrides: [String: PanelRefreshMode] = [:]
    /// Each followed session's git summary and running agents, to tell its `git` and `agent` events.
    private var lastSeen: [SessionID: (git: GitSummary?, running: Set<AgentID>)] = [:]
    private var followers: [Task<Void, Never>] = []
    private var watches: [String: any FileWatchHandle] = [:]
    /// Set by `stop()`: nothing runs or is watched after it.
    private var stopped = false
    private let log = Logger(subsystem: "dev.percolator.daemon", category: "panels")

    init(
        store: StateStore, catalog: PanelCatalog, runner: PanelRunner, hostID: HostID,
        watching: any FileWatching = FSEventsWatching(latency: 0.2, youthRescans: nil), now: @escaping @Sendable () -> Date = Date.init,
        clock: any Clock<Duration> = ContinuousClock(), coalesce: Duration = PanelRefreshScheduler.defaultCoalesce
    ) {
        self.store = store
        self.catalog = catalog
        self.runner = runner
        self.hostID = hostID
        self.watching = watching
        self.now = now
        scheduler = PanelRefreshScheduler(clock: clock, coalesce: coalesce)
        scheduler.onFire { [weak self] tab in await self?.refreshInBackground(tab) }
    }

    /// Follows the shown panel tabs, changes of the host's refresh overrides and session changes (git, agent turns).
    /// The overrides in force at start come from `setOverrides` (the daemon seeds them without an event). Tests drive
    /// `setVisible`, `setOverrides` and `sessionChanged` directly.
    func start(visibility: SessionVisibility, hub: EventHub) {
        guard !stopped, followers.isEmpty else { return }
        let shown = visibility.panelTabUpdates()
        followers.append(Task { [weak self] in
            for await tabs in shown { await self?.setVisible(tabs) }
        })
        let first = hub.subscribe()
        followers.append(Task { [weak self] in
            var events = first
            while !Task.isCancelled {
                for await sequenced in events {
                    switch sequenced.event {
                    case .sessionUpserted(let session): await self?.sessionChanged(session)
                    case .hostSettingsUpdated(let settings): await self?.setOverrides(settings.panelRefresh ?? [:])
                    default: break
                    }
                }
                // The hub cut this stream off (fell behind): a missed event only delays a refresh until the next one.
                guard !Task.isCancelled else { return }
                events = hub.subscribe()
            }
        })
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
            drop(tab)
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
        scheduler.stop()
        for follower in followers { follower.cancel() }
        followers.removeAll()
        let tasks = entries.values.compactMap(\.task)
        for task in tasks { task.cancel() }
        for entry in entries.values { entry.pathWatch?.stop() }
        entries.removeAll()
        lastSeen.removeAll()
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
        entry.inFlight = true
        entry.dirty = false
        let generation = entry.generation
        entry.task = Task { await self.perform(target, trigger: trigger, generation: generation) }
        entries[target.tabID] = entry
    }

    private func perform(_ target: PanelTabTarget, trigger: Trigger, generation: Int) async {
        scheduler.started(target.tabID)
        await run(target, trigger: trigger, generation: generation)
        guard isCurrent(target.tabID, generation), var entry = entries[target.tabID] else { return }
        entry.inFlight = false
        let again = entry.dirty
        entry.dirty = false
        entries[target.tabID] = entry
        // Read now, not when the run began: an override set during the run holds.
        let plan = entry.panel.flatMap { panel in entry.refresh.map { plan(panel: panel, spec: $0) } } ?? .none
        scheduler.ran(target.tabID, plan: plan)
        if again { schedule(target, trigger: .refresh) }
    }

    /// One run of the tab. It records the panel's `refresh` (`setRefresh`; nil when it can't run or waits for approval).
    private func run(_ target: PanelTabTarget, trigger: Trigger, generation: Int) async {
        let tab: PanelTab
        let place: (Session, Project, URL)
        do {
            tab = try await store.panelTab(target.tabID, in: target.sessionID)
            place = try await self.place(target.sessionID)
        } catch {
            return forget(target.tabID, generation: generation)
        }
        let (session, project, checkout) = place
        follow(session)
        let catalog = catalog
        let lookup = await BlockingIO.runToCompletion { () -> (PanelDefinition?, String?) in
            guard let definition = catalog.definition(named: tab.panel, checkout: checkout) else { return (nil, nil) }
            guard definition.source == .project else { return (definition, nil) }
            return (definition, try? PanelFolderHash.hash(of: definition.folder))
        }
        guard isCurrent(target.tabID, generation) else { return }
        watch(roots: catalog.roots(checkout: checkout).map(\.0), for: target.tabID)
        guard let definition = lookup.0 else {
            setRefresh(target.tabID, panel: nil, spec: nil, checkout: checkout)
            describe(target.tabID, folder: nil, problem: .notFound)
            return await finish(target.tabID, generation, failure: PanelRunFailure(message: "There's no panel named \(tab.panel) here"))
        }
        let manifest: PanelManifest
        switch definition.manifest {
        case .success(let parsed):
            manifest = parsed
            describe(target.tabID, folder: definition.folder.path, problem: nil)
            await setFacets(target, manifest: parsed, badge: nil, setsBadge: false)
            // `setFacets` suspends: a newer run may have started meanwhile.
            guard isCurrent(target.tabID, generation) else { return }
        case .failure(let error):
            setRefresh(target.tabID, panel: nil, spec: nil, checkout: checkout)
            describe(target.tabID, folder: definition.folder.path, problem: error.isNewerAPI ? .needsNewer : nil)
            return await finish(target.tabID, generation, failure: PanelRunFailure(message: error.message))
        }
        if definition.source == .project {
            guard let hash = lookup.1 else {
                setRefresh(target.tabID, panel: nil, spec: nil, checkout: checkout)
                return await finish(target.tabID, generation, failure: PanelRunFailure(message: "Couldn't read the panel's folder"))
            }
            let approved = project.trustedPanels?[definition.name]
            guard approved == hash else {
                setRefresh(target.tabID, panel: nil, spec: nil, checkout: checkout)
                let approval = PanelApproval(panel: definition.name, path: definition.folder.path, hash: hash, changed: approved != nil)
                return await update(target.tabID) { $0.approval = approval; $0.running = false }
            }
        }
        setRefresh(target.tabID, panel: definition.name, spec: manifest.refresh, checkout: checkout)
        await update(target.tabID) { $0.approval = nil; $0.running = true }
        let context = PanelContext(host: hostID, project: project, session: session, checkout: checkout, branch: Self.branch(of: session))
        let event: JSONValue = .object(["kind": .string(trigger.rawValue)])
        do {
            let tree = try await runner.run(definition, manifest: manifest, event: event, state: tab.state, props: tab.props, context: context)
            guard isCurrent(target.tabID, generation) else { return }
            let at = now()
            await update(target.tabID) { $0.tree = tree; $0.error = nil; $0.updatedAt = at; $0.running = false }
            guard isCurrent(target.tabID, generation) else { return }
            await setFacets(target, manifest: manifest, badge: tree.badge, setsBadge: true)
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

    /// The view's folder and problem as this run's lookup found them; published with the run's next update.
    private func describe(_ tab: PanelTabID, folder: String?, problem: PanelProblem?) {
        entries[tab]?.view.folder = folder
        entries[tab]?.view.problem = problem
    }

    /// The tab's stored title, symbol and (when `setsBadge`) badge (#1419): a hidden tab draws them without its tree. A tab
    /// or session gone meanwhile has nothing to name.
    private func setFacets(_ target: PanelTabTarget, manifest: PanelManifest, badge: PanelBadge?, setsBadge: Bool) async {
        try? await store.setPanelFacets(
            of: target.tabID, in: target.sessionID, title: manifest.title, symbol: manifest.symbol, badge: badge, setsBadge: setsBadge)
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
        drop(tab)
        releaseUnusedWatches()
    }

    /// The tab's entry, refresh timer and path watch go (and its session's followed state with its last tab).
    private func drop(_ tab: PanelTabID) {
        guard let entry = entries.removeValue(forKey: tab) else { return }
        entry.pathWatch?.stop()
        scheduler.forget(tab)
        let session = entry.view.sessionID
        if !entries.values.contains(where: { $0.view.sessionID == session }) { lastSeen[session] = nil }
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

    // MARK: - Background refresh (#1418)

    /// The panel tabs some client shows now.
    func setVisible(_ tabs: Set<PanelTabID>) {
        scheduler.setVisible(tabs)
    }

    /// The host's refresh overrides changed: every tab of a panel whose mode in force changed is re-planned.
    func setOverrides(_ map: [String: PanelRefreshMode]) {
        guard map != overrides else { return }
        overrides = map
        for (id, entry) in entries {
            guard let panel = entry.panel, let spec = entry.refresh else { continue }
            scheduler.replan(id, plan: plan(panel: panel, spec: spec))
        }
    }

    /// A session changed: its tabs listening to `git` rerun when its git summary did, those listening to `agent` when one
    /// of its agents finished a turn. Only sessions with a panel tab are followed; the first sight only records one.
    func sessionChanged(_ session: Session) {
        let running = Set(session.agents.filter { $0.turn == .running }.map(\.id))
        let last = lastSeen[session.id]
        let followed = session.status != .archived && entries.values.contains { $0.view.sessionID == session.id }
        lastSeen[session.id] = followed ? (session.git, running) : nil
        guard let last, followed else { return }
        var events: Set<PanelRefreshSpec.Event> = []
        if last.git != session.git { events.insert(.git) }
        if !last.running.subtracting(running).isEmpty { events.insert(.agent) }
        guard !events.isEmpty else { return }
        for (id, entry) in entries where entry.view.sessionID == session.id {
            if let spec = entry.refresh, !spec.on.isDisjoint(with: events) { scheduler.trigger(id) }
        }
    }

    /// Starts following `session` (its tab runs): its next upsert is compared with what it is now.
    private func follow(_ session: Session) {
        guard lastSeen[session.id] == nil else { return }
        lastSeen[session.id] = (session.git, Set(session.agents.filter { $0.turn == .running }.map(\.id)))
    }

    /// The scheduler asks for a run: now, or once the run in flight is over.
    private func refreshInBackground(_ tab: PanelTabID) {
        guard !stopped, var entry = entries[tab] else { return }
        guard !entry.inFlight else {
            entry.dirty = true
            entries[tab] = entry
            return
        }
        schedule(PanelTabTarget(sessionID: entry.view.sessionID, tabID: tab), trigger: .refresh)
    }

    /// The mode in force for `panel`: the host's override, else the manifest's.
    private func plan(panel: String, spec: PanelRefreshSpec) -> PanelRefreshScheduler.Plan {
        PanelRefreshScheduler.Plan(every: spec.every, mode: overrides[panel] ?? spec.hidden)
    }

    /// Records the tab's panel and `refresh` (nil: it can't run) and watches its `refresh.watch` paths in `checkout`.
    private func setRefresh(_ tab: PanelTabID, panel: String?, spec: PanelRefreshSpec?, checkout: URL) {
        guard var entry = entries[tab] else { return }
        entry.panel = panel
        entry.refresh = spec
        let paths = spec?.watch ?? []
        // FSEvents reports canonical paths (`/private/var/…`): `realpath`, as `resolvingSymlinksInPath` drops `/private`.
        let root = paths.isEmpty ? "" : (realpath(checkout.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? checkout.path)
        let key = paths.isEmpty ? [] : [root] + paths
        if key != entry.pathWatchKey {
            entry.pathWatch?.stop()
            entry.pathWatch = nil
            entry.pathWatchKey = key
            if !paths.isEmpty, !stopped {
                let covered = paths.map { $0 == "." ? root : "\(root)/\($0)" }
                entry.pathWatch = watching.watch(
                    URL(fileURLWithPath: root, isDirectory: true),
                    isRelevant: { path in covered.contains { path == $0 || path.hasPrefix($0 + "/") } },
                    onChange: { [scheduler] in scheduler.trigger(tab) })
            }
        }
        entries[tab] = entry
    }

    /// Whether the tab watches its `refresh.watch` paths (tests).
    func watchesPaths(of tab: PanelTabID) -> Bool { entries[tab]?.pathWatch != nil }

    /// The gap the tab's refresh timer waits, nil without one (tests).
    func armedGap(of tab: PanelTabID) -> Duration? { scheduler.armedGap(tab) }

    /// The host's refresh overrides in force (tests).
    var overridesInForce: [String: PanelRefreshMode] { overrides }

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
