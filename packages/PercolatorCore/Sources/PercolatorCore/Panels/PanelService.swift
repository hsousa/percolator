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
/// A person's click (#1424, `act`) runs only what the tab's last good tree carries; a callback run is never superseded:
/// callbacks of a tab run one at a time in click order, and any other run asked for meanwhile waits for them (`held`).
actor PanelService {
    /// What a run is for; the program reads it as `event.kind`.
    enum Trigger: Equatable, Sendable {
        /// The tab was opened or first viewed.
        case open
        /// The toolbar's values changed (`panel.setState`).
        case state
        /// A file in a panels folder changed, or the person approved the panel.
        case reload
        /// The panel's own `refresh`: its timer, a watched path or a session event (#1418).
        case refresh(PanelRefreshCause)

        /// The program's `event`: its `kind`, and for a refresh only session events asked for, their names (`on`, #1649).
        var event: JSONValue {
            switch self {
            case .open: .object(["kind": .string("open")])
            case .state: .object(["kind": .string("state")])
            case .reload: .object(["kind": .string("reload")])
            case .refresh(.other): .object(["kind": .string("refresh")])
            case .refresh(.events(let events)):
                .object(["kind": .string("refresh"), "on": .array(events.map(\.rawValue).sorted().map { .string($0) })])
            }
        }

        /// The one run for this and an earlier trigger still waiting: a background refresh never names it.
        func replacing(_ earlier: Trigger?) -> Trigger {
            guard case .refresh(let cause) = self, let earlier else { return self }
            guard case .refresh(let waiting) = earlier else { return earlier }
            return .refresh(cause.merged(with: waiting))
        }

        /// Whether the tab still needs the full refresh a `stale` tree asks for (#1655), once this trigger's run came to
        /// `outcome`. A refresh never asks for another, so a panel that always prints `stale` doesn't loop.
        func owesRefresh(after outcome: RunOutcome, owed: Bool) -> Bool {
            switch (self, outcome) {
            case (.refresh(.other), _), (_, .notRun): false
            case (.refresh(.events), _): owed
            case (.open, .tree(let tree)), (.reload, .tree(let tree)): tree.stale == true
            case (.state, .tree(let tree)): owed || tree.stale == true
            case (.open, .failed), (.reload, .failed): false
            case (.state, .failed): owed
            }
        }
    }

    /// What one run of a tab came to.
    enum RunOutcome: Sendable {
        case tree(PanelTree)
        /// The program ran and failed (kept as the view's error).
        case failed(PanelRunFailure)
        /// Nothing ran to completion: the tab closed, a newer run took over, or the panel waits for approval or isn't there.
        case notRun(ProtocolError)
    }

    /// What the daemon did for a click's verb (`PanelCommand`, run by `RequestHandler`).
    enum VerbOutcome: Sendable {
        case done(PanelClientEffect?)
        /// It opened a tab, or showed the one it already had: `PanelActed.openedTab` (#1695).
        case opened(Surface)
        /// `session.create` with a remote matching several or none of this host's projects: the person picks.
        case pick(remote: String, projects: [ProjectID], create: PanelSessionCreate)
    }

    typealias Perform = @Sendable (PanelCommand, PanelTabTarget) async throws -> VerbOutcome

    /// A `pickProject` the person hasn't answered: the next pick with its token creates the session.
    private struct PendingPick {
        var token: String
        var projects: [ProjectID]
        var create: PanelSessionCreate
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
        var dirty: PanelRefreshCause?
        /// The panel printed a `stale` tree (#1655) and no full refresh has finished since: a run that took over the
        /// refresh it asked for (a filter typed meanwhile, a loaded detail) is followed by it.
        var owesRefresh = false
        /// The background run to make once nothing runs.
        var followUp: PanelRefreshCause? { owesRefresh ? .other : dirty }
        /// The panel's name and `refresh` at its last run that got as far as running the program.
        var panel: String?
        var refresh: PanelRefreshSpec?
        /// That run's manifest, to tell whether a changed setting changes the prop values it gives.
        var declared: PanelManifest?
        /// Whose overrides apply to it (#1429): the host's for a host or bundled panel, its project's for a project one.
        var scope: PanelScope = .host
        /// The project of the session the tab is in, once it ran (for the project-wide `sessions` event, #1479).
        var projectID: ProjectID?
        /// The project's sessions as its last run was given them, for a tab listening to `sessions`.
        var sessionsGiven = PanelSessionsGiven()
        /// The host's sessions on an issue as its last run was given them, for a tab listening to `workItems`.
        var workItemsGiven = PanelWorkItemsGiven()
        /// The watch on the manifest's `refresh.watch` paths, and what it covers (canonical checkout + paths).
        var pathWatch: (any FileWatchHandle)?
        var pathWatchKey: [String] = []
        /// Callback runs asked for and not over (queued or running); while any are, other runs wait as `held`.
        var callbacks = 0
        var held: Trigger?
        /// The last callback queued: the next one starts after it.
        var callbackTail: Task<Void, Never>?
        var callbackWork: [UUID: Task<RunOutcome, Never>] = [:]
        var pick: PendingPick?
        /// What the manifest of the run that drew `view.tree` lets its clicks run (#1478).
        var allowed: Set<PanelCommand.Verb> = []
    }

    let store: StateStore
    let catalog: PanelCatalog
    let customizer: PanelCustomizer
    let runner: PanelRunner
    let hostID: HostID
    private let watching: any FileWatching
    let now: @Sendable () -> Date
    /// Times `check` runs; the scheduler's too.
    let clock: any Clock<Duration>
    private let scheduler: PanelRefreshScheduler
    private var entries: [PanelTabID: Entry] = [:]
    /// What replaces the manifests' `refresh` (#1418, #1429) and prop defaults (#1486): `HostSettings.panelRefresh|panelEvery|
    /// panelProps` and each project's `ProjectSettings.panels` (ADR 0058).
    private(set) var overrides = PanelOverrideSet()
    /// Each panel's last run (a tab's or a check's), per scope and name (#1429); memory only.
    var lastRuns: [PanelScope: [String: PanelLastRun]] = [:]
    /// Each followed session's git summary, running agents and tabs, to tell its `git`, `agent` and `tabs` events.
    private var lastSeen: [SessionID: Seen] = [:]
    private var followers: [Task<Void, Never>] = []
    private var watches: [String: any FileWatchHandle] = [:]
    /// Set by `stop()`: nothing runs or is watched after it.
    private(set) var stopped = false
    /// Each `panel.check` program in flight, for `stop()` to end (#1426).
    var checks: [UUID: OutsideRun] = [:]
    var images: PanelImages
    /// The Mac apps that draw `panel.check` pictures (#1427, ADR 0052); `DaemonServer` adds and removes them.
    nonisolated let renderers: PanelRenderers
    private let log = Logger(subsystem: "dev.percolator.daemon", category: "panels")

    init(
        store: StateStore, catalog: PanelCatalog, origins: URL, runner: PanelRunner, hostID: HostID,
        watching: any FileWatching = FSEventsWatching(latency: 0.2, youthRescans: nil), now: @escaping @Sendable () -> Date = Date.init,
        clock: any Clock<Duration> = ContinuousClock(), coalesce: Duration = PanelRefreshScheduler.defaultCoalesce,
        renderers: PanelRenderers? = nil, trash: @escaping @Sendable (URL) throws -> Void = PanelCustomizer.moveToTrash,
        imageHosts: PanelImageHosts? = nil, imageFetcher: PanelImageFetcher = PanelImageFetcher()
    ) {
        images = PanelImages(hosts: imageHosts ?? PanelImageHosts(database: nil, host: hostID), fetcher: imageFetcher)
        self.renderers = renderers ?? PanelRenderers(clock: clock)
        self.store = store
        self.catalog = catalog
        customizer = PanelCustomizer(catalog: catalog, origins: origins, trash: trash)
        self.runner = runner
        self.hostID = hostID
        self.watching = watching
        self.now = now
        self.clock = clock
        scheduler = PanelRefreshScheduler(clock: clock, coalesce: coalesce)
        scheduler.onFire { [weak self] tab, cause in await self?.refreshInBackground(tab, cause: cause) }
    }

    /// Follows the shown panel tabs, changes of the host's and the projects' panel settings and session changes (git, agent turns).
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
                    case .sessionRemoved(let removed): await self?.sessionRemoved(removed)
                    case .projectRemoved(let removed): await self?.projectRemoved(removed.projectID)
                    case .hostSettingsUpdated(let settings): await self?.setOverrides(settings: settings)
                    case .projectUpserted(let project): await self?.projectChanged(project.id)
                    default: break
                    }
                }
                // The hub cut this stream off (fell behind): a missed event only delays a refresh until the next one.
                guard !Task.isCancelled else { return }
                events = hub.subscribe()
                await self?.syncSettings()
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

    /// `panel.trust`: approves a project panel `params.panel` at `params.hash`, then reruns its tabs in the project. Names
    /// exactly one of a session (its checkout's panel) or a project (its root checkout's, from Settings, #1429), else
    /// `invalidRequest`. Not a project panel: `invalidRequest` from a session, `panelNotFound` from a project; a folder that
    /// no longer hashes to `params.hash` `panelUntrusted`.
    func trust(_ params: PanelTrustParams) async throws {
        let project: Project
        let checkout: URL
        switch (params.sessionID, params.projectID) {
        case (let sessionID?, nil):
            (_, project, checkout) = try await place(sessionID)
        case (nil, let projectID?):
            guard let found = await store.project(projectID) else { throw ProtocolError(code: .notFound, message: "No such project \(projectID)") }
            (project, checkout) = (found, Self.rootCheckout(of: found))
        default:
            throw ProtocolError(code: .invalidRequest, message: "Approve a panel of one session or one project")
        }
        let catalog = catalog
        guard let definition = await BlockingIO.runToCompletion({ catalog.definition(named: params.panel, checkout: checkout) }) else {
            throw Self.notFound(params.panel)
        }
        guard definition.source == .project else {
            if params.projectID != nil { throw Self.notFound(params.panel) }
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
        log.info("Approved project panel \(params.panel, privacy: .public) of \(project.id.description, privacy: .public)")
        for session in await store.sessions(in: project.id) {
            for tab in session.panelTabs ?? [] where tab.panel == params.panel && entries[tab.id] != nil {
                schedule(PanelTabTarget(sessionID: session.id, tabID: tab.id), trigger: .reload)
            }
        }
    }

    /// The project's root checkout, whose panels Settings lists (#1429).
    static func rootCheckout(of project: Project) -> URL { URL(fileURLWithPath: project.path, isDirectory: true) }

    /// The tabs were closed: their runs stop and their views go.
    func forget(_ tabs: [PanelTabID]) {
        for tab in tabs {
            entries[tab]?.task?.cancel()
            for work in (entries[tab]?.callbackWork ?? [:]).values { work.cancel() }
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

    /// Reruns every tab of `panel` that has run (its folder came or went, #1430).
    func rerun(panel: String) async {
        for target in await targets(of: panel) { schedule(target, trigger: .reload) }
    }

    /// What the tabs of `panel` offer changed without a run.
    func updateCustomization(of panel: String, from: PanelCustomization, to: PanelCustomization) async {
        for target in await targets(of: panel) {
            await update(target.tabID) { if $0.customization == from { $0.customization = to } }
        }
    }

    private func targets(of panel: String) async -> [PanelTabTarget] {
        var targets: [PanelTabTarget] = []
        for target in entries.values.map({ PanelTabTarget(sessionID: $0.view.sessionID, tabID: $0.view.tabID) }) {
            if (try? await store.panelTab(target.tabID, in: target.sessionID))?.panel == panel { targets.append(target) }
        }
        return targets.filter { entries[$0.tabID] != nil }
    }

    /// Stops every run (returning once each program is gone) and watch, and refuses new ones (daemon stop).
    func stop() async {
        stopped = true
        scheduler.stop()
        for follower in followers { follower.cancel() }
        followers.removeAll()
        let tasks = entries.values.compactMap(\.task)
        for task in tasks { task.cancel() }
        let callbacks = entries.values.flatMap(\.callbackWork.values)
        for work in callbacks { work.cancel() }
        let checking = Array(checks.values)
        for check in checking { check.cancel() }
        checks.removeAll()
        await renderers.stop()
        for entry in entries.values { entry.pathWatch?.stop() }
        entries.removeAll()
        lastSeen.removeAll()
        for watch in watches.values { watch.stop() }
        watches.removeAll()
        for task in tasks { await task.value }
        for work in callbacks { _ = await work.value }
        for check in checking { await check.ended() }
    }

    // MARK: - Runs

    private func schedule(_ target: PanelTabTarget, trigger: Trigger) {
        guard !stopped else { return }
        if var entry = entries[target.tabID], entry.callbacks > 0 {
            // Runs once the callbacks are over, reading the newest state then; a background refresh never names it.
            entry.held = trigger.replacing(entry.held)
            entries[target.tabID] = entry
            return
        }
        var entry = entries[target.tabID] ?? Entry(view: PanelView(sessionID: target.sessionID, tabID: target.tabID))
        entry.task?.cancel()
        entry.generation += 1
        entry.inFlight = true
        entry.dirty = nil
        let generation = entry.generation
        entry.task = Task { await self.perform(target, trigger: trigger, generation: generation) }
        entries[target.tabID] = entry
    }

    private func perform(_ target: PanelTabTarget, trigger: Trigger, generation: Int) async {
        scheduler.started(target.tabID)
        let outcome = await run(target, event: trigger.event, generation: generation)
        guard isCurrent(target.tabID, generation), var entry = entries[target.tabID] else { return }
        entry.inFlight = false
        entry.owesRefresh = trigger.owesRefresh(after: outcome, owed: entry.owesRefresh)
        let again = entry.followUp
        entry.dirty = nil
        entries[target.tabID] = entry
        // Read now, not when the run began: an override set during the run holds.
        let plan = entry.panel.flatMap { panel in entry.refresh.map { plan(panel: panel, scope: entry.scope, project: entry.projectID, spec: $0) } } ?? .none
        // Not when a full refresh follows at once: that one starts the interval over.
        scheduler.ran(target.tabID, plan: plan, keepsInterval: trigger == .refresh(.events([.workItems])) && again != .other)
        if let again { schedule(target, trigger: .refresh(again)) }
    }

    /// One run of the tab with `event` on stdin. It records the panel's `refresh` (`setRefresh`; nil when it can't run or
    /// waits for approval). A printed `then` or `stale` is never kept in the view (only the run's caller reads it).
    private func run(_ target: PanelTabTarget, event: JSONValue, generation: Int) async -> RunOutcome {
        let tab: PanelTab
        let place: (Session, Project, URL)
        do {
            tab = try await store.panelTab(target.tabID, in: target.sessionID)
            place = try await self.place(target.sessionID)
        } catch {
            forget(target.tabID, generation: generation)
            return .notRun(Self.closed)
        }
        let (session, project, checkout) = place
        follow(session)
        // Its first run here: from now on `projectChanged` keeps them.
        if overrides.projects[project.id] == nil { overrides.projects[project.id] = project.settings?.panels ?? [:] }
        let catalog = catalog
        let customizer = customizer
        let lookup = await BlockingIO.runToCompletion { () -> (PanelDefinition?, String?, PanelCustomization?) in
            guard let definition = catalog.definition(named: tab.panel, checkout: checkout) else { return (nil, nil, nil) }
            guard definition.source == .project else { return (definition, nil, customizer.customization(of: definition)) }
            return (definition, try? PanelFolderHash.hash(of: definition.folder), nil)
        }
        guard isCurrent(target.tabID, generation) else { return .notRun(Self.superseded) }
        watch(roots: catalog.roots(checkout: checkout).map(\.0), for: target.tabID)
        entries[target.tabID]?.view.customization = lookup.2
        guard let definition = lookup.0 else {
            setRefresh(target.tabID, panel: nil, scope: .host, spec: nil, checkout: checkout)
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
            guard isCurrent(target.tabID, generation) else { return .notRun(Self.superseded) }
        case .failure(let error):
            setRefresh(target.tabID, panel: nil, scope: .host, spec: nil, checkout: checkout)
            describe(target.tabID, folder: definition.folder.path, problem: error.isNewerAPI ? .needsNewer : nil)
            return await finish(target.tabID, generation, failure: PanelRunFailure(message: error.message))
        }
        if definition.source == .project {
            guard let hash = lookup.1 else {
                setRefresh(target.tabID, panel: nil, scope: .host, spec: nil, checkout: checkout)
                return await finish(target.tabID, generation, failure: PanelRunFailure(message: "Couldn't read the panel's folder"))
            }
            let approved = project.trustedPanels?[definition.name]
            guard approved == hash else {
                setRefresh(target.tabID, panel: nil, scope: .host, spec: nil, checkout: checkout)
                let approval = PanelApproval(
                    panel: definition.name, path: definition.folder.path, hash: hash, changed: approved != nil, capabilities: manifest.capabilities)
                await update(target.tabID) { $0.approval = approval; $0.running = false }
                return .notRun(ProtocolError(code: .panelUntrusted, message: "Approve \(definition.name) to run it"))
            }
        }
        let scope = PanelScope(definition, in: project.id)
        entries[target.tabID]?.projectID = project.id
        entries[target.tabID]?.sessionsGiven.reset()
        entries[target.tabID]?.workItemsGiven.reset()
        entries[target.tabID]?.declared = manifest
        setRefresh(target.tabID, panel: definition.name, scope: scope, spec: manifest.refresh, checkout: checkout)
        let imageHosts = images.hosts.hosts(of: PanelImageKey(scope: scope, panel: definition.name))
        await update(target.tabID) { $0.approval = nil; $0.running = true; $0.imageHosts = imageHosts }
        // Read after `setRefresh`: a change from here on reruns the tab.
        let context = await context(manifest: manifest, session: session, project: project, checkout: checkout)
        if manifest.refresh.on.contains(.sessions) {
            let sessions = if let given = context.sessions { given } else { await store.sessions(in: project.id) }
            guard isCurrent(target.tabID, generation) else { return .notRun(Self.superseded) }
            entries[target.tabID]?.sessionsGiven.record(sessions, in: project)
        }
        if manifest.refresh.on.contains(.workItems) {
            let sessions = if let given = context.workItems { given } else { await store.sessionsOnWorkItems }
            guard isCurrent(target.tabID, generation) else { return .notRun(Self.superseded) }
            entries[target.tabID]?.workItemsGiven.record(sessions)
        }
        let started = Self.instant(clock)
        do {
            // Read at the start of the run: a value set during it runs the tab again (`setOverrides`).
            let saved = overrides.layers(for: definition.name, in: scope, project: project.id).map { $0.props ?? [:] }
            let output = try await runner.run(
                definition, manifest: manifest, event: event, state: tab.state, saved: saved, props: tab.props, context: context)
            let tree = output.tree
            let warnings = PanelTreeCheck.capabilityWarnings(tree, manifest: manifest)
            recordRun(definition.name, scope: scope, PanelLastRun(
                at: now(), milliseconds: Self.milliseconds(since: started, on: clock), stderr: output.stderr, warnings: warnings.isEmpty ? nil : warnings))
            guard isCurrent(target.tabID, generation) else { return .notRun(Self.superseded) }
            let at = now()
            var shown = tree
            shown.then = nil
            shown.stale = nil
            entries[target.tabID]?.allowed = manifest.allowed
            await update(target.tabID) {
                $0.tree = shown; $0.error = nil; $0.updatedAt = at; $0.running = false
                // A newer tree settles failed clicks: what they acted on was redrawn.
                let running = $0.acts?.filter { $0.value == .running } ?? [:]
                $0.acts = running.isEmpty ? nil : running
            }
            guard isCurrent(target.tabID, generation) else { return .tree(tree) }
            await setFacets(target, manifest: manifest, badge: tree.badge, setsBadge: true)
            return .tree(tree)
        } catch is CancellationError {
            return .notRun(Self.superseded)
        } catch {
            let failure = error as? PanelRunFailure ?? PanelRunFailure(message: error.localizedDescription)
            let milliseconds = Self.milliseconds(since: started, on: clock)
            recordRun(definition.name, scope: scope, PanelLastRun(at: now(), milliseconds: milliseconds, error: Self.runError(failure, at: now()), stderr: failure.stderr))
            return await finish(target.tabID, generation, failure: failure)
        }
    }

    private func finish(_ tab: PanelTabID, _ generation: Int, failure: PanelRunFailure) async -> RunOutcome {
        guard isCurrent(tab, generation) else { return .notRun(Self.superseded) }
        let error = Self.runError(failure, at: now())
        await update(tab) { $0.error = error; $0.running = false; $0.approval = nil }
        return .failed(failure)
    }

    static func runError(_ failure: PanelRunFailure, at: Date) -> PanelRunError {
        PanelRunError(message: failure.message, stderr: failure.stderr, exitCode: failure.exitCode, at: at)
    }

    static let closed = ProtocolError(code: .notFound, message: "The panel tab is closed")
    static let superseded = ProtocolError(code: .panelActionGone, message: "The panel ran again before this finished")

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

    /// The panel the tab runs, as its images are kept; with a `url`, only while its last good tree draws Markdown.
    func imagePanel(of tab: PanelTabID, drawing url: String? = nil) -> PanelImageKey? {
        guard let entry = entries[tab], let panel = entry.panel,
              url.map({ url in entry.view.tree.map { PanelTreeCheck.carries(.link(url: url), in: $0) } ?? false }) ?? true else { return nil }
        return PanelImageKey(scope: entry.scope, panel: panel)
    }

    func publishImageHosts(of key: PanelImageKey) async {
        for tab in entries.keys where imagePanel(of: tab) == key { await update(tab) { $0.imageHosts = images.hosts.hosts(of: key) } }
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
    func place(_ sessionID: SessionID) async throws -> (Session, Project, URL) {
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

    // MARK: - Clicks (#1424)

    /// A person's click (`panel.act`): what it names must be in the tab's last good tree; a callback runs the program (one
    /// at a time per tab, never superseded) and its `then` runs after it; other verbs go to `perform`. The click shows as
    /// `acts[key]` running, then is gone or `failed` with the reason. Answers what the clicking client must do.
    func act(_ params: PanelActParams, perform: Perform) async throws -> PanelActed {
        let target = PanelTabTarget(sessionID: params.sessionID, tabID: params.tabID)
        _ = try await store.panelTab(target.tabID, in: target.sessionID)
        guard !stopped else { throw ProtocolError(code: .unsupported, message: "Percolator is stopping") }
        await setAct(target.tabID, key: params.key, to: .running)
        do {
            let acted = try await click(params.input, on: target, perform: perform)
            await setAct(target.tabID, key: params.key, to: nil)
            return acted
        } catch {
            let message = (error as? ProtocolError)?.message ?? error.localizedDescription
            await setAct(target.tabID, key: params.key, to: .failed(message))
            throw error
        }
    }

    private func click(_ input: PanelUserInput, on target: PanelTabTarget, perform: Perform) async throws -> PanelActed {
        if case .pick(let token, let project) = input {
            guard let pending = entries[target.tabID]?.pick, pending.token == token else {
                throw ProtocolError(code: .panelActionGone, message: "That choice is no longer open: click the panel's button again")
            }
            guard pending.projects.isEmpty || pending.projects.contains(project) else {
                throw ProtocolError(code: .invalidRequest, message: "That project wasn't one of the choices")
            }
            guard await store.project(project) != nil else { throw ProtocolError(code: .notFound, message: "No such project \(project)") }
            // Answered by another click meanwhile.
            guard entries[target.tabID]?.pick?.token == token else {
                throw ProtocolError(code: .panelActionGone, message: "That choice is no longer open: click the panel's button again")
            }
            entries[target.tabID]?.pick = nil
            var create = pending.create
            create.remote = nil
            create.project = project
            return try await answer(to: perform(.sessionCreate(create), target), on: target)
        }
        guard let tree = entries[target.tabID]?.view.tree, PanelTreeCheck.carries(input, in: tree) else {
            throw ProtocolError(code: .panelActionGone, message: "The panel changed: what you clicked isn't there anymore")
        }
        switch input {
        case .action(let verb, let rows):
            var extra: [String: JSONValue] = [:]
            if let rows { extra["rows"] = .array(rows.map(JSONValue.string)) }
            return try await run(verb, extra: extra, on: target, perform: perform)
        case .submit(let form, let verb, let values):
            return try await run(verb, extra: ["form": .string(form), "values": .object(values)], on: target, perform: perform)
        case .check(let row, let value, let verb):
            return try await run(verb, extra: ["row": .string(row), "value": .bool(value)], on: target, perform: perform)
        case .move(let move):
            let moved: JSONValue = .object([
                "card": .string(move.card), "from": .string(move.from), "to": .string(move.to), "index": .number(Double(move.index)),
            ])
            let tree = try await callback(.object(["kind": .string("callback"), "id": .string(move.callback), "move": moved]), on: target)
            return try await runThen(of: tree, on: target, perform: perform)
        case .detail(let row):
            let tree = try await callback(Self.detailEvent(row), on: target)
            return try await runThen(of: tree, on: target, perform: perform)
        case .reloadDetail(let row):
            // The client asked by itself: no click, so no `then` (ADR 0050) and no refresh for a `stale` answer (#1655: the
            // client asks again after each refresh whose tree lacks the detail).
            _ = try await callback(Self.detailEvent(row), on: target, isClick: false)
            return PanelActed()
        case .pick:
            return PanelActed()
        case .link(let url):
            // Whoever wrote the text chose the address: checked, declared and opened as the panel's own `open.url`.
            return try await run(PanelVerb(verb: PanelCommand.Verb.openURL.rawValue, arguments: ["url": .string(url)]), extra: [:], on: target, perform: perform)
        }
    }

    private static func detailEvent(_ row: String) -> JSONValue { .object(["kind": .string("detail"), "row": .string(row)]) }

    /// Runs the clicked verb: a callback with the click's fields (`extra`), then its `then`; any other verb as is.
    private func run(_ verb: PanelVerb, extra: [String: JSONValue], on target: PanelTabTarget, perform: Perform) async throws -> PanelActed {
        let command = try PanelCommand.parse(verb)
        try permit(verb, on: target)
        guard case .callback(let id, let arguments) = command else {
            return try await answer(to: perform(command, target), on: target)
        }
        var event = extra
        event["kind"] = .string("callback")
        event["id"] = .string(id)
        if !arguments.isEmpty { event["args"] = .object(arguments) }
        return try await runThen(of: try await callback(.object(event), on: target), on: target, perform: perform)
    }

    /// A callback's `then`, under the same click: any verb but another callback or a refresh.
    private func runThen(of tree: PanelTree, on target: PanelTabTarget, perform: Perform) async throws -> PanelActed {
        guard let then = tree.then else { return PanelActed() }
        let next: PanelCommand
        do {
            next = try PanelCommand.parse(then)
        } catch {
            throw ProtocolError(code: .invalidRequest, message: "The panel's then: \(error.message)")
        }
        guard next.isChainable else {
            throw ProtocolError(code: .invalidRequest, message: "The panel's then can't be \(then.verb): only one callback runs per click")
        }
        try permit(then, on: target)
        return try await answer(to: perform(next, target), on: target)
    }

    /// Refuses a verb that needs declaring (`PanelCommand.Verb.needsCapability`) and the manifest of the tab's tree doesn't
    /// declare (#1478): the click's failed mark names it.
    private func permit(_ verb: PanelVerb, on target: PanelTabTarget) throws(ProtocolError) {
        guard let name = PanelCommand.Verb(rawValue: verb.verb), name.needsCapability else { return }
        guard entries[target.tabID]?.allowed.contains(name) == true else {
            throw ProtocolError(code: .invalidRequest, message: "This panel doesn't declare \(name.rawValue) in panel.json's capabilities")
        }
    }

    /// A pick waits for the person (one per tab: a newer one replaces it).
    private func answer(to outcome: VerbOutcome, on target: PanelTabTarget) -> PanelActed {
        switch outcome {
        case .done(let effect):
            return PanelActed(effect: effect)
        case .opened(let tab):
            return PanelActed(openedTab: tab)
        case .pick(let remote, let projects, let create):
            let token = UUID().uuidString.lowercased()
            entries[target.tabID]?.pick = PendingPick(token: token, projects: projects, create: create)
            return PanelActed(effect: .pickProject(token: token, remote: remote, projects: projects))
        }
    }

    /// One callback (or lazy detail) run: queued behind the tab's earlier callbacks, superseding any other run in flight,
    /// never superseded itself; runs asked for meanwhile wait (`held`) and go once the last callback is over. Not cancelled
    /// by the caller going away (the click still happens); closing the tab or stopping the daemon cancels it.
    private func callback(_ event: JSONValue, on target: PanelTabTarget, isClick: Bool = true) async throws -> PanelTree {
        guard var entry = entries[target.tabID] else { throw Self.closed }
        entry.callbacks += 1
        let previous = entry.callbackTail
        let id = UUID()
        let work = Task { () -> RunOutcome in
            await previous?.value
            return await self.performCallback(target, event: event, isClick: isClick)
        }
        entry.callbackTail = Task { _ = await work.value }
        entry.callbackWork[id] = work
        entries[target.tabID] = entry
        let outcome = await work.value
        settleCallback(target, id: id)
        switch outcome {
        case .tree(let tree): return tree
        case .failed(let failure): throw ProtocolError(code: .launchFailed, message: failure.message)
        case .notRun(let error): throw entries[target.tabID] == nil ? Self.closed : error
        }
    }

    private func performCallback(_ target: PanelTabTarget, event: JSONValue, isClick: Bool) async -> RunOutcome {
        guard !Task.isCancelled, !stopped, var entry = entries[target.tabID] else { return .notRun(Self.closed) }
        entry.task?.cancel()
        entry.generation += 1
        entry.inFlight = true
        let generation = entry.generation
        entries[target.tabID] = entry
        scheduler.started(target.tabID)
        let outcome = await run(target, event: event, generation: generation)
        if isCurrent(target.tabID, generation) {
            entries[target.tabID]?.inFlight = false
            if isClick, case .tree(let tree) = outcome, tree.stale == true { entries[target.tabID]?.owesRefresh = true }
        }
        return outcome
    }

    /// A callback is over: with none left, the refresh timer re-plans and a held run (or a background one) goes.
    private func settleCallback(_ target: PanelTabTarget, id: UUID) {
        guard var entry = entries[target.tabID] else { return }
        entry.callbackWork[id] = nil
        entry.callbacks -= 1
        guard entry.callbacks == 0 else {
            entries[target.tabID] = entry
            return
        }
        entry.callbackTail = nil
        let held = entry.followUp.map { Trigger.refresh($0).replacing(entry.held) } ?? entry.held
        entry.held = nil
        entry.dirty = nil
        entries[target.tabID] = entry
        let plan = entry.panel.flatMap { panel in entry.refresh.map { plan(panel: panel, scope: entry.scope, project: entry.projectID, spec: $0) } } ?? .none
        scheduler.ran(target.tabID, plan: plan)
        if let held { schedule(target, trigger: held) }
    }

    private func setAct(_ tab: PanelTabID, key: String?, to state: PanelActState?) async {
        guard let key else { return }
        await update(tab) {
            var acts = $0.acts ?? [:]
            acts[key] = state
            $0.acts = acts.isEmpty ? nil : acts
        }
    }

    // MARK: - Background refresh (#1418)

    /// The panel tabs some client shows now.
    func setVisible(_ tabs: Set<PanelTabID>) {
        scheduler.setVisible(tabs)
    }

    /// The host's panel settings changed (#1418, #1429, #1486).
    func setOverrides(settings: HostSettings) {
        var changed = overrides
        changed.refresh = settings.panelRefresh ?? [:]
        changed.every = settings.panelEvery ?? [:]
        changed.props = settings.panelProps ?? [:]
        setOverrides(changed)
    }

    /// A project changed: its panel settings (ADR 0058) as the store has them now, so a late event never brings old ones back.
    func projectChanged(_ id: ProjectID) async {
        let project = await store.project(id)
        guard let project else { return forgetSettings(of: id) }
        var changed = overrides
        changed.projects[id] = project.settings?.panels ?? [:]
        setOverrides(changed)
    }

    /// Events may have been missed: every project's (a removed one's go) and the host's settings are read again.
    func syncSettings() async {
        if let settings = await store.hostSettings { setOverrides(settings: settings) }
        for id in await Set(store.projects.map(\.id)).union(overrides.projects.keys) { await projectChanged(id) }
    }

    func forgetSettings(of project: ProjectID) { overrides.projects[project] = nil }

    /// Only the host panels' refresh modes changed (tests).
    func setOverrides(_ map: [String: PanelRefreshMode]) {
        var changed = overrides
        changed.refresh = map
        setOverrides(changed)
    }

    /// A tab whose interval or mode in force changed is re-planned; one whose prop values in force changed runs again (#1486):
    /// not one whose nearer layer replaces the changed value (#1516).
    private func setOverrides(_ set: PanelOverrideSet) {
        guard set != overrides else { return }
        let before = overrides
        overrides = set
        var stale: [PanelTabTarget] = []
        for (id, entry) in entries {
            guard let panel = entry.panel else { continue }
            if let spec = entry.refresh,
               before.values(for: panel, in: entry.scope, project: entry.projectID) != set.values(for: panel, in: entry.scope, project: entry.projectID) {
                scheduler.replan(id, plan: plan(panel: panel, scope: entry.scope, project: entry.projectID, spec: spec))
            }
            guard let manifest = entry.declared else { continue }
            func inForce(_ set: PanelOverrideSet) -> [String: JSONValue] {
                manifest.props(saved: set.layers(for: panel, in: entry.scope, project: entry.projectID).map { $0.props ?? [:] }, own: nil)
            }
            if inForce(before) != inForce(set) { stale.append(PanelTabTarget(sessionID: entry.view.sessionID, tabID: id)) }
        }
        for target in stale { schedule(target, trigger: .reload) }
    }

    /// What a followed session was at its last upsert.
    private struct Seen {
        var git: GitSummary?
        var running: Set<AgentID>
        var tabs: [JSONValue]

        init(_ session: Session) {
            git = session.git
            running = Set(session.agents.filter { $0.turn == .running }.map(\.id))
            tabs = PanelContextState.tabs(of: session).entries
        }
    }

    /// A session changed: its tabs listening to `git` rerun when its git summary did, those listening to `agent` when one
    /// of its agents finished a turn, those listening to `tabs` when its tabs did. Only sessions with a panel tab are
    /// followed; the first sight only records one. Tabs of the project listening to `sessions` rerun when it differs from
    /// what their last run was given (`PanelSessionsGiven`).
    func sessionChanged(_ session: Session) {
        sessionsChanged(in: session.projectID, session.id, to: session)
        workItemsChanged { $0.changed(session.id, to: session) }
        let now = Seen(session)
        let last = lastSeen[session.id]
        let followed = session.status != .archived && entries.values.contains { $0.view.sessionID == session.id }
        lastSeen[session.id] = followed ? now : nil
        guard let last, followed else { return }
        var events: Set<PanelRefreshSpec.Event> = []
        if last.git != session.git { events.insert(.git) }
        if !last.running.subtracting(now.running).isEmpty { events.insert(.agent) }
        if last.tabs != now.tabs { events.insert(.tabs) }
        guard !events.isEmpty else { return }
        for (id, entry) in entries where entry.view.sessionID == session.id {
            let heard = events.intersection(entry.refresh?.on ?? [])
            if !heard.isEmpty { scheduler.trigger(id, cause: .events(heard)) }
        }
    }

    /// A session whose creation failed is gone without an upsert: tabs listening to `sessions` rerun if they were given it.
    func sessionRemoved(_ removed: SessionRemoved) {
        sessionsChanged(in: removed.projectID, removed.sessionID, to: nil)
        workItemsChanged { $0.changed(removed.sessionID, to: nil) }
    }

    /// A removed project's sessions are gone without an event of their own.
    func projectRemoved(_ id: ProjectID) {
        workItemsChanged { $0.removed(id) }
    }

    /// The `workItems` event (#1649), for each tab of the host listening to it whose last run was given something else.
    private func workItemsChanged(_ changed: (inout PanelWorkItemsGiven) -> Bool) {
        for (tab, entry) in entries where entry.refresh?.on.contains(.workItems) == true {
            var given = entry.workItemsGiven
            guard changed(&given) else { continue }
            entries[tab]?.workItemsGiven = given
            scheduler.trigger(tab, cause: .events([.workItems]))
        }
    }

    /// The `sessions` event (#1479), for each tab of the project listening to it that was given something else.
    private func sessionsChanged(in project: ProjectID, _ id: SessionID, to session: Session?) {
        for (tab, entry) in entries where entry.projectID == project && entry.refresh?.on.contains(.sessions) == true {
            if entries[tab]?.sessionsGiven.changed(id, to: session) == true { scheduler.trigger(tab, cause: .events([.sessions])) }
        }
    }

    /// Starts following `session` (its tab runs): its next upsert is compared with what it is now.
    private func follow(_ session: Session) {
        guard lastSeen[session.id] == nil else { return }
        lastSeen[session.id] = Seen(session)
    }

    /// The scheduler asks for a run: now, or once the run in flight is over.
    private func refreshInBackground(_ tab: PanelTabID, cause: PanelRefreshCause) {
        guard !stopped, var entry = entries[tab] else { return }
        guard !entry.inFlight else {
            entry.dirty = cause.merged(with: entry.dirty)
            entries[tab] = entry
            return
        }
        schedule(PanelTabTarget(sessionID: entry.view.sessionID, tabID: tab), trigger: .refresh(cause))
    }

    /// The interval and mode in force for `panel` of `scope`: its scope's override, else the manifest's.
    private func plan(panel: String, scope: PanelScope, project: ProjectID?, spec: PanelRefreshSpec) -> PanelRefreshScheduler.Plan {
        let (every, mode) = overrides.values(for: panel, in: scope, project: project)
        return PanelRefreshScheduler.Plan(every: every.map(PanelOverrideSet.interval) ?? spec.every, mode: mode ?? spec.hidden)
    }

    /// Records the tab's panel and `refresh` (nil: it can't run) and watches its `refresh.watch` paths in `checkout`.
    private func setRefresh(_ tab: PanelTabID, panel: String?, scope: PanelScope, spec: PanelRefreshSpec?, checkout: URL) {
        guard var entry = entries[tab] else { return }
        entry.panel = panel
        entry.scope = scope
        entry.refresh = spec
        // Known before the first run's end (`ran` waits for its facets): a session event meanwhile isn't lost (#1499).
        scheduler.planned(tab, plan: panel.flatMap { panel in spec.map { plan(panel: panel, scope: scope, project: entry.projectID, spec: $0) } } ?? .none)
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
    var overridesInForce: [String: PanelRefreshMode] { overrides.refresh }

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
