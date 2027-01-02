import PercolatorProtocol

/// Cleans the names and titles a remote host sends (#534, ADR 0007) with `DeviceName.cleaned`, as they reach a remote
/// `DaemonStore` (`cleansNames`): Welcome, events, answers and notifications. Text left empty stays empty. Agent
/// transcripts and tool details are not names and pass as they are.
enum RemoteNames {
    static func clean(_ welcome: Welcome) -> Welcome {
        var welcome = welcome
        welcome.snapshot.projects = welcome.snapshot.projects.map(clean)
        welcome.snapshot.sessions = welcome.snapshot.sessions.map(clean)
        welcome.snapshot.accounts = welcome.snapshot.accounts.map(clean)
        welcome.snapshot.sidebar = welcome.snapshot.sidebar.map(clean)
        welcome.snapshot.hostSettings = welcome.snapshot.hostSettings.map(clean)
        welcome.snapshot.vmImage = welcome.snapshot.vmImage.map(clean)
        welcome.snapshot.projectClones = welcome.snapshot.projectClones.map(clean)
        welcome.snapshot.mergeQueues = welcome.snapshot.mergeQueues.map(clean)
        // #1515: shown in the sidebar.
        welcome.snapshot.databaseProblem = welcome.snapshot.databaseProblem?.cleaned
        return welcome
    }

    static func clean(_ event: Event) -> Event {
        switch event {
        case .projectUpserted(let project): .projectUpserted(clean(project))
        case .sessionUpserted(let session): .sessionUpserted(clean(session))
        case .sidebar(let layout): .sidebar(clean(layout))
        case .accountsUpdated(let accounts): .accountsUpdated(accounts.map(clean))
        case .devicesUpdated(let devices): .devicesUpdated(devices.map(clean))
        case .pairingRequested(let info): .pairingRequested(clean(info))
        case .remoteStatusUpdated(let status): .remoteStatusUpdated(clean(status))
        case .browserTabState(let state): .browserTabState(BrowserTabState(sessionID: state.sessionID, tab: clean(state.tab)))
        case .hostSettingsUpdated(let settings): .hostSettingsUpdated(clean(settings))
        case .vmImageUpdated(let state): .vmImageUpdated(clean(state))
        case .projectClones(let clones): .projectClones(ProjectClones(clones: clones.clones.map(clean)))
        case .mergeQueueUpdated(let queue): .mergeQueueUpdated(clean(queue))
        default: event
        }
    }

    static func clean(_ response: Response) -> Response {
        switch response {
        case .project(let project): .project(clean(project))
        case .projectClone(let clone): .projectClone(clean(clone))
        case .session(let session): .session(clean(session))
        case .agent(let agent): .agent(clean(agent))
        case .sessionCreated(let created): .sessionCreated(SessionCreated(session: clean(created.session), promptError: created.promptError, agentID: created.agentID))
        case .sidebarLayout(let layout): .sidebarLayout(clean(layout))
        case .accounts(let accounts): .accounts(accounts.map(clean))
        case .account(let account): .account(clean(account))
        case .devices(let devices): .devices(devices.map(clean))
        case .pairing(let info): .pairing(clean(info))
        case .remoteStatus(let status): .remoteStatus(clean(status))
        case .simulatorServices(let state): .simulatorServices(clean(state))
        case .mergeQueueLog(let log):
            .mergeQueueLog(MergeQueueLog(
                parts: log.parts.map { .init(name: DeviceName.cleaned($0.name), text: plain($0.text), isCut: $0.isCut == true) },
                summary: log.summary.map(clean)))
        default: response
        }
    }

    /// #1268: an archive refusal's children are named in the alert.
    static func clean(_ error: ProtocolError) -> ProtocolError {
        var error = error
        error.children = error.children?.map { child in
            var child = child
            child.name = DeviceName.cleaned(child.name)
            return child
        }
        return error
    }

    static func clean(_ note: HostNotification) -> HostNotification {
        HostNotification(
            id: note.id, sessionID: note.sessionID, kind: note.kind, approval: note.approval, limitKind: note.limitKind,
            resetsAt: note.resetsAt, terminalID: note.terminalID, title: note.title.map(DeviceName.cleaned),
            body: note.body.map(DeviceName.cleaned), agentID: note.agentID
        )
    }

    static func clean(_ settings: HostSettings) -> HostSettings {
        var settings = settings
        settings.name = settings.name.map(DeviceName.cleaned)
        settings.simulatorServices = settings.simulatorServices?.map(clean)
        return settings
    }

    /// #1323: the remote table's names and effects, its devices' names, the remote repo's entitlement paths.
    static func clean(_ state: SimulatorServicesState) -> SimulatorServicesState {
        var state = state
        state.services = state.services.map(clean)
        state.devices = state.devices.map { device in
            var device = device
            device.name = DeviceName.cleaned(device.name)
            return device
        }
        state.suggestions = state.suggestions.map { suggestion in
            var suggestion = suggestion
            suggestion.entitlement = DeviceName.cleaned(suggestion.entitlement)
            suggestion.file = DeviceName.cleaned(suggestion.file)
            suggestion.feature = suggestion.feature.map(DeviceName.cleaned)
            return suggestion
        }
        state.features = state.features?.map { feature in
            var feature = feature
            feature.name = DeviceName.cleaned(feature.name)
            return feature
        }
        return state
    }

    static func clean(_ service: SimulatorServicesState.Service) -> SimulatorServicesState.Service {
        var service = service
        service.name = DeviceName.cleaned(service.name)
        service.effect = DeviceName.cleaned(service.effect)
        service.entitlement = service.entitlement.map { .init(key: DeviceName.cleaned($0.key), file: DeviceName.cleaned($0.file)) }
        return service
    }

    /// #1726: shown while it clones, and why it failed. Try Again reads the address again (`CloneSource`).
    /// What the person approves (#1732): nothing hidden in it, nothing cut.
    static func clean(_ request: ProjectRequest) -> ProjectRequest {
        var request = request
        request.path = request.path.map(plain)
        request.url = request.url.map(plain)
        request.name = request.name.map(plain)
        request.parent = request.parent.map(plain)
        request.reason = plain(request.reason)
        let message = request.failure?.message.map(plain)
        request.failure?.message = message
        return request
    }

    static func clean(_ clone: ProjectClone) -> ProjectClone {
        var clone = clone
        clone.url = plain(clone.url)
        clone.path = plain(clone.path)
        let message = clone.failure?.message.map(plain)
        clone.failure?.message = message
        return clone
    }

    static func clean(_ state: VMImageState) -> VMImageState {
        var state = state
        state.images = state.images?.map { image in
            VMImage(build: DeviceName.cleaned(image.build), name: DeviceName.cleaned(image.name), sizeBytes: image.sizeBytes)
        }
        state.currentBuild = state.currentBuild.map(DeviceName.cleaned)
        let step = state.setup?.step.map(DeviceName.cleaned)
        state.setup?.step = step
        state.failure = state.failure.map(DeviceName.cleaned)
        return state
    }

    /// #1591: a remote queue's words. The command is what the person approves: never cut, only without hidden characters, so
    /// they approve what they see.
    static func clean(_ queue: ProjectMergeQueue) -> ProjectMergeQueue {
        var queue = queue
        if var pause = queue.pause {
            pause.message = plain(pause.message)
            pause.output = pause.output.map(plain)
            queue.pause = pause
        }
        queue.consent = queue.consent.map(clean)
        if var request = queue.request {
            request.destination = clean(request.destination)
            request.verify = request.verify.map(plain)
            request.landed = request.landed.map(plain)
            request.replaces = request.replaces.map(clean)
            queue.request = request
        }
        if var shared = queue.shared {
            shared.verify = shared.verify.map(plain)
            shared.landed = shared.landed.map(plain)
            queue.shared = shared
        }
        if var folder = queue.folder {
            folder.detail = folder.detail.map(plain)
            folder.hookFailure = folder.hookFailure.map(plain)
            queue.folder = folder
        }
        queue.entries = queue.entries.map(clean)
        queue.recent = queue.recent.map(clean)
        return queue
    }

    private static func clean(_ consent: MergeQueueConsent) -> MergeQueueConsent {
        var consent = consent
        consent.destination = clean(consent.destination)
        consent.verify = consent.verify.map(plain)
        consent.landed = consent.landed.map(plain)
        return consent
    }

    private static func clean(_ destination: MergeQueueDestination) -> MergeQueueDestination {
        MergeQueueDestination(remote: plain(destination.remote), url: plain(destination.url), branch: plain(destination.branch))
    }

    private static func clean(_ landing: QueuedLanding) -> QueuedLanding {
        var landing = landing
        landing.commit = DeviceName.cleaned(landing.commit)
        landing.landedCommit = landing.landedCommit.map(DeviceName.cleaned)
        landing.summary = landing.summary.map(plain)
        landing.notice = landing.notice.map(plain)
        if var failure = landing.failure {
            failure.message = plain(failure.message)
            landing.failure = failure
        }
        return landing
    }

    private static func clean(_ summary: LandingSummary) -> LandingSummary {
        func commits(_ list: [LandingSummary.Commit]) -> [LandingSummary.Commit] {
            list.map { .init(id: DeviceName.cleaned($0.id), title: plain($0.title)) }
        }
        var summary = summary
        summary.branch = summary.branch.map(DeviceName.cleaned)
        summary.commit = DeviceName.cleaned(summary.commit)
        summary.base = summary.base.map(DeviceName.cleaned)
        for index in summary.steps.indices { summary.steps[index].command = summary.steps[index].command.map(plain) }
        for index in summary.builds.indices { summary.builds[index].label = plain(summary.builds[index].label) }
        summary.commits = commits(summary.commits)
        summary.newCommits = commits(summary.newCommits)
        summary.failure = summary.failure.map { .init(kind: $0.kind, message: plain($0.message)) }
        summary.notice = summary.notice.map(plain)
        return summary
    }

    /// Without control and invisible characters, but for line breaks and tabs; not cut.
    private static func plain(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar == "\n" || scalar == "\t": scalars.append(scalar)
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: continue
            default: scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// A path shown on one line, cut far past any real one.
    private static func line(_ text: String) -> String {
        String(plain(text).map { $0.isNewline || $0 == "\t" ? " " : $0 }.prefix(512))
    }

    static func clean(_ project: Project) -> Project {
        var project = project
        project.name = DeviceName.cleaned(project.name)
        // #1729: shown as where the name and icon come from.
        if var name = project.detected?.name {
            name.value = DeviceName.cleaned(name.value)
            name.file = name.file.map(line)
            name.key = name.key.map(DeviceName.cleaned)
            project.detected?.name = name
        }
        if let path = project.detected?.icon?.path { project.detected?.icon?.path = line(path) }
        return project
    }

    static func clean(_ session: Session) -> Session {
        var session = session
        session.name = DeviceName.cleaned(session.name)
        for index in session.terminals.indices {
            session.terminals[index].name = DeviceName.cleaned(session.terminals[index].name)
        }
        session.browserTabs = session.browserTabs?.map(clean)
        // #1419: a panel tab's title and badge come from a remote panel program.
        session.panelTabs = session.panelTabs?.map(clean)
        session.projectRequests = session.projectRequests?.map(clean)
        session.agents = session.agents.map(clean)
        session.closedAgents = session.closedAgents?.map(clean)
        return session
    }

    static func clean(_ agent: Agent) -> Agent {
        var agent = agent
        agent.name = agent.name.map(DeviceName.cleaned)
        agent.title = agent.title.map(DeviceName.cleaned)
        // #698: the agent's one-line report is shown in the sidebar tooltip.
        if var outcome = agent.outcome {
            outcome.summary = DeviceName.cleaned(outcome.summary)
            agent.outcome = outcome
        }
        return agent
    }

    static func clean(_ tab: BrowserTab) -> BrowserTab {
        var tab = tab
        tab.title = tab.title.map(DeviceName.cleaned)
        return tab
    }

    static func clean(_ tab: PanelTab) -> PanelTab {
        var tab = tab
        tab.title = tab.title.map(DeviceName.cleaned)
        if var badge = tab.badge {
            badge.text = DeviceName.cleaned(badge.text)
            tab.badge = badge
        }
        return tab
    }

    static func clean(_ layout: SidebarLayout) -> SidebarLayout {
        var layout = layout
        layout.entries = layout.entries.map { entry in
            guard case .group(var group) = entry else { return entry }
            group.name = DeviceName.cleaned(group.name)
            return .group(group)
        }
        layout.spaces = layout.spaces.map { space in
            var space = space
            space.name = DeviceName.cleaned(space.name)
            return space
        }
        return layout
    }

    static func clean(_ account: Account) -> Account {
        var account = account
        account.label = DeviceName.cleaned(account.label)
        account.orgName = account.orgName.map(DeviceName.cleaned)
        return account
    }

    static func clean(_ device: Device) -> Device {
        var device = device
        device.name = DeviceName.cleaned(device.name)
        return device
    }

    static func clean(_ info: PairingInfo) -> PairingInfo {
        var info = info
        info.deviceName = info.deviceName.map(DeviceName.cleaned)
        return info
    }

    static func clean(_ status: RemoteStatus) -> RemoteStatus {
        var status = status
        status.pendingPairing = status.pendingPairing.map(clean)
        return status
    }
}
