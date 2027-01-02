// swiftlint:disable file_length - the wire models stay in one file; each request type is next to the result that answers it
import Foundation

public enum ClientKind: String, Codable, Hashable, Sendable, CaseIterable {
    case mac, ios, cli, test
    /// Added in 55 (#258): a per-session tool process (the percolator MCP server) authenticating with `Hello.token`.
    case tool
}

public struct Hello: Codable, Hashable, Sendable {
    public var protocolVersion: Int
    public var clientKind: ClientKind
    /// "local" or "remote"; nil from a client that predates it.
    public var transport: String?
    /// The paired device's display name (remote clients); nil otherwise.
    public var deviceName: String?
    /// The invitation proof of a device pairing from a link (remote clients); nil otherwise.
    public var invitation: InvitationProof?
    /// The tool-session token a `.tool` client proves itself with. Added in 55 (#258); nil otherwise.
    public var token: String?
    /// The single-use ticket from the XPC rendezvous that makes a local connection the person (`PersonTicket`). Added in
    /// 87 (#488, ADR 0005); one that isn't `PersonTicket.isValid` decodes as nil and is never encoded.
    public var personTicket: String?
    /// Asks a daemon of ANOTHER protocol version to restart once its agents are idle (ADR 0006): honoured only on the
    /// local socket from a non-tool client, answered with `VersionMismatch.drain`. Frozen like the rest of `Hello`;
    /// a wrong-typed value reads as nil. Added in 89 (#494).
    public var restartWhenIdle: Bool?
    /// The oldest daemon protocol this client accepts (`ProtocolVersion.minimumPeer`); nil from a client that predates it,
    /// read as its own `protocolVersion` (exact match). Malformed or < 1 reads nil. Added in 163 (#1142, ADR 0036).
    public var minimumPeer: Int?
    /// This client draws `panel.render` pictures (ADR 0052): the Mac app sets it, its menu bar helper doesn't. Only true
    /// is sent; a wrong type reads nil. Added in 211 (#1427).
    public var drawsPanels: Bool?

    public init(
        protocolVersion: Int, clientKind: ClientKind, transport: String? = nil, deviceName: String? = nil,
        invitation: InvitationProof? = nil, token: String? = nil, personTicket: String? = nil, restartWhenIdle: Bool? = nil,
        minimumPeer: Int? = nil, drawsPanels: Bool? = nil
    ) {
        self.minimumPeer = minimumPeer
        self.drawsPanels = drawsPanels
        self.protocolVersion = protocolVersion
        self.clientKind = clientKind
        self.transport = transport
        self.deviceName = deviceName
        self.invitation = invitation
        self.token = token
        self.personTicket = personTicket
        self.restartWhenIdle = restartWhenIdle
    }

    private enum CodingKeys: String, CodingKey {
        case protocolVersion, clientKind, transport, deviceName, invitation, token, personTicket, restartWhenIdle, minimumPeer, drawsPanels
    }

    /// The window this client accepts.
    public var window: ProtocolWindow { ProtocolWindow(current: protocolVersion, minimumPeer: minimumPeer) }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
        clientKind = try container.decode(ClientKind.self, forKey: .clientKind)
        transport = try container.decodeIfPresent(String.self, forKey: .transport)
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName)
        invitation = try container.decodeIfPresent(InvitationProof.self, forKey: .invitation)
        token = try container.decodeIfPresent(String.self, forKey: .token)
        let ticket = try? container.decodeIfPresent(String.self, forKey: .personTicket)
        personTicket = ticket.flatMap { PersonTicket.isValid($0) ? $0 : nil }
        restartWhenIdle = (try? container.decodeIfPresent(Bool.self, forKey: .restartWhenIdle)) ?? nil
        minimumPeer = ProtocolWindow.floor((try? container.decodeIfPresent(Int.self, forKey: .minimumPeer)) ?? nil)
        drawsPanels = (try? container.decodeIfPresent(Bool.self, forKey: .drawsPanels)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(protocolVersion, forKey: .protocolVersion)
        try container.encode(clientKind, forKey: .clientKind)
        try container.encodeIfPresent(transport, forKey: .transport)
        try container.encodeIfPresent(deviceName, forKey: .deviceName)
        try container.encodeIfPresent(invitation, forKey: .invitation)
        try container.encodeIfPresent(token, forKey: .token)
        try container.encodeIfPresent(personTicket.flatMap { PersonTicket.isValid($0) ? $0 : nil }, forKey: .personTicket)
        try container.encodeIfPresent(restartWhenIdle, forKey: .restartWhenIdle)
        try container.encodeIfPresent(minimumPeer, forKey: .minimumPeer)
        try container.encodeIfPresent(drawsPanels == true ? true : nil, forKey: .drawsPanels)
    }
}

public struct Snapshot: Codable, Hashable, Sendable {
    public var projects: [Project]
    public var sessions: [Session]
    public var accounts: [Account]
    /// Latest usage windows per account id. Added in 24.
    public var usage: [AccountID: AccountUsage]
    /// The providers this host knows, available or not. Added in 39.
    public var providers: [ProviderInfo]
    /// The models each provider offers on this host; a provider is missing until the daemon has its list. Added in 39
    /// (replacing 24's `modelCatalog`, Claude's list).
    public var modelCatalogs: [ProviderID: [ModelInfo]]
    /// The host's sidebar layout (effective); nil from a daemon that predates it. Added in 66 (#304).
    public var sidebar: SidebarLayout?
    /// The host-wide default account; nil is the Default account (and what a daemon that predates it sends). Added in 33.
    public var defaultAccountID: AccountID?
    /// Each provider's host-wide default account; a provider with none (the Default account) has no entry, and
    /// `"default"` is never stored. Claude's entry equals `defaultAccountID`. Added in 39 (#221).
    public var defaultAccountIDs: [ProviderID: AccountID]
    /// Each provider's host slash commands (the startup probe's, without any project's own); a provider is missing
    /// until known. Added in 35; per provider since 39.
    public var slashCommands: [ProviderID: [String]]
    /// Each provider's host slash commands with description and argument hint; a superset of `slashCommands` (missing until known). Added in 53 (#269).
    public var slashCommandDetails: [ProviderID: [SlashCommandDetail]]
    /// How often each slash command ran on this host, per provider and name (`SlashCommandUse`); empty from a daemon that
    /// predates it, omitted when empty, a bad entry drops itself only. Added in 112 (#824).
    public var slashCommandUsage: [ProviderID: [String: SlashCommandUse]]
    /// The watched volumes below `disk.lowSpace` at the monitor's latest check (`disk.lowSpaceState`); empty when none,
    /// before the first check, or from a daemon that predates it; omitted when empty, a bad entry drops itself only.
    /// Live state, never persisted. Added in 113 (#806).
    public var lowSpaceVolumes: [DiskLowVolume]
    /// Whether the daemon has Full Disk Access (`HostAccess.fullDiskAccess`); nil from a daemon that predates it. Added in 44 (#243).
    public var fullDiskAccess: Bool?
    /// The host's settings (`host.setSetting`); nil from a daemon that predates it, and when the field doesn't decode
    /// (a bad value never costs the whole welcome). Added in 65 (#212).
    public var hostSettings: HostSettings?
    /// The daemon waiting for its agents to go idle before it restarts or quits; nil when none, from a daemon that
    /// predates it, or when it doesn't decode. Live state, never persisted. Added in 89 (#494).
    public var drain: DaemonDrain?
    /// The UI-test VM images as the daemon last knew them; nil from a daemon that runs no `xcslot` or predates it, or when
    /// it doesn't decode. Live state, never persisted. Added in 150 (#1045).
    public var vmImage: VMImageState?
    /// Why the host's stored projects and sessions aren't in this snapshot; nil when they are, from a daemon that predates
    /// it, or when it doesn't decode. Fixed for a daemon's run, never persisted. Added in 216 (#1515).
    public var databaseProblem: DatabaseProblem?
    /// The projects' merge queues (`mergeQueue.updated`); empty when none was used or from a daemon that predates it,
    /// omitted when empty, a bad entry drops itself only. Added in 235 (#1591).
    public var mergeQueues: [ProjectMergeQueue]
    /// The host's clones (`project.clones`); empty from a daemon that predates it, omitted when empty, a bad entry drops
    /// itself only. Live state, never persisted. Added in 275 (#1726).
    public var projectClones: [ProjectClone]

    public init(
        projects: [Project], sessions: [Session], accounts: [Account] = [], usage: [AccountID: AccountUsage] = [:],
        providers: [ProviderInfo] = [], modelCatalogs: [ProviderID: [ModelInfo]] = [:], sidebar: SidebarLayout? = nil,
        defaultAccountID: AccountID? = nil, defaultAccountIDs: [ProviderID: AccountID] = [:],
        slashCommands: [ProviderID: [String]] = [:], fullDiskAccess: Bool? = nil,
        slashCommandDetails: [ProviderID: [SlashCommandDetail]] = [:], hostSettings: HostSettings? = nil, drain: DaemonDrain? = nil,
        slashCommandUsage: [ProviderID: [String: SlashCommandUse]] = [:], lowSpaceVolumes: [DiskLowVolume] = [],
        vmImage: VMImageState? = nil, databaseProblem: DatabaseProblem? = nil, mergeQueues: [ProjectMergeQueue] = [],
        projectClones: [ProjectClone] = []
    ) {
        self.projects = projects
        self.sessions = sessions
        self.accounts = accounts
        self.usage = usage
        self.providers = providers
        self.modelCatalogs = modelCatalogs
        self.sidebar = sidebar
        self.defaultAccountID = defaultAccountID
        self.defaultAccountIDs = defaultAccountIDs
        self.slashCommands = slashCommands
        self.slashCommandDetails = slashCommandDetails
        self.slashCommandUsage = slashCommandUsage
        self.lowSpaceVolumes = lowSpaceVolumes
        self.fullDiskAccess = fullDiskAccess
        self.hostSettings = hostSettings
        self.drain = drain
        self.vmImage = vmImage
        self.databaseProblem = databaseProblem
        self.mergeQueues = mergeQueues
        self.projectClones = projectClones
    }

    private enum CodingKeys: String, CodingKey {
        case projects, sessions, accounts, usage, providers, modelCatalogs, sidebar, defaultAccountID, defaultAccountIDs, slashCommands, slashCommandDetails, fullDiskAccess,
            hostSettings, drain, slashCommandUsage, lowSpaceVolumes, vmImage, databaseProblem, mergeQueues, projectClones
    }

    /// Tolerant: a daemon that predates accounts sends none.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projects = try container.decode([Project].self, forKey: .projects)
        sessions = try container.decode([Session].self, forKey: .sessions)
        accounts = try container.decodeIfPresent([Account].self, forKey: .accounts) ?? []
        usage = try container.decodeIfPresent([AccountID: AccountUsage].self, forKey: .usage) ?? [:]
        providers = try container.decodeIfPresent([ProviderInfo].self, forKey: .providers) ?? []
        modelCatalogs = try container.decodeIfPresent([ProviderID: [ModelInfo]].self, forKey: .modelCatalogs) ?? [:]
        sidebar = try container.decodeIfPresent(SidebarLayout.self, forKey: .sidebar)
        defaultAccountID = try container.decodeIfPresent(AccountID.self, forKey: .defaultAccountID)
        defaultAccountIDs = try container.decodeIfPresent([ProviderID: AccountID].self, forKey: .defaultAccountIDs) ?? [:]
        slashCommands = try container.decodeIfPresent([ProviderID: [String]].self, forKey: .slashCommands) ?? [:]
        slashCommandDetails = try container.decodeIfPresent([ProviderID: [SlashCommandDetail]].self, forKey: .slashCommandDetails) ?? [:]
        slashCommandUsage = SlashCommandUsageCoding.snapshot(container, forKey: .slashCommandUsage)
        lowSpaceVolumes = container.decodeLossyList(DiskLowVolume.self, forKey: .lowSpaceVolumes) ?? []
        fullDiskAccess = try container.decodeIfPresent(Bool.self, forKey: .fullDiskAccess)
        hostSettings = (try? container.decodeIfPresent(HostSettings.self, forKey: .hostSettings)) ?? nil
        drain = (try? container.decodeIfPresent(DaemonDrain.self, forKey: .drain)) ?? nil
        vmImage = (try? container.decodeIfPresent(VMImageState.self, forKey: .vmImage)) ?? nil
        databaseProblem = (try? container.decodeIfPresent(DatabaseProblem.self, forKey: .databaseProblem)) ?? nil
        mergeQueues = container.decodeLossyList(ProjectMergeQueue.self, forKey: .mergeQueues) ?? []
        projectClones = container.decodeLossyList(ProjectClone.self, forKey: .projectClones) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(projects, forKey: .projects)
        try container.encode(sessions, forKey: .sessions)
        try container.encode(accounts, forKey: .accounts)
        try container.encode(usage, forKey: .usage)
        try container.encode(providers, forKey: .providers)
        try container.encode(modelCatalogs, forKey: .modelCatalogs)
        try container.encodeIfPresent(sidebar, forKey: .sidebar)
        try container.encodeIfPresent(defaultAccountID, forKey: .defaultAccountID)
        try container.encode(defaultAccountIDs, forKey: .defaultAccountIDs)
        try container.encode(slashCommands, forKey: .slashCommands)
        if !slashCommandDetails.isEmpty { try container.encode(slashCommandDetails, forKey: .slashCommandDetails) }
        if !slashCommandUsage.isEmpty { try container.encode(slashCommandUsage, forKey: .slashCommandUsage) }
        if !lowSpaceVolumes.isEmpty { try container.encode(lowSpaceVolumes, forKey: .lowSpaceVolumes) }
        try container.encodeIfPresent(fullDiskAccess, forKey: .fullDiskAccess)
        try container.encodeIfPresent(hostSettings, forKey: .hostSettings)
        try container.encodeIfPresent(drain, forKey: .drain)
        try container.encodeIfPresent(vmImage, forKey: .vmImage)
        try container.encodeIfPresent(databaseProblem, forKey: .databaseProblem)
        if !mergeQueues.isEmpty { try container.encode(mergeQueues, forKey: .mergeQueues) }
        if !projectClones.isEmpty { try container.encode(projectClones, forKey: .projectClones) }
    }
}

public struct Welcome: Codable, Hashable, Sendable {
    public var protocolVersion: Int
    public var daemonVersion: String
    public var hostID: HostID
    public var snapshot: Snapshot
    /// Seq of the last event already reflected in `snapshot`; later events have a greater seq.
    public var seq: UInt64
    /// Identifies one run of the daemon: `seq` restarts at 0 with every run, so a client resuming from a seq it
    /// remembers may only trust it when this matches the epoch it saw that seq under. `nil` from a daemon that predates it.
    public var epoch: String?
    /// The host's current reachable addresses for a remote connection (`ws://…`); nil from a local connection, an older daemon or when it has none.
    public var routes: [String]?
    /// True only for a local connection the person gate counts as an unverified caller (no redeemed person ticket, #561):
    /// its person-only requests are refused (`personRequired`) and its browser requests act as an agent's. Nil otherwise,
    /// and from an older daemon. Display only: the daemon decides, never the client.
    public var unverified: Bool?
    /// The LAN subnets of `routes`' addresses (#969, `RemoteNetwork.lanSubnets`): a client skips a LAN address route on a
    /// network it isn't on. Nil from a local connection or an older daemon (try every route); malformed entries dropped.
    public var lanSubnets: [String]?
    /// The oldest peer protocol the daemon accepts (`ProtocolVersion.minimumPeer`); nil from a daemon that predates it
    /// (exact match). Malformed or < 1 reads nil. Added in 163 (#1142, ADR 0036).
    public var minimumPeer: Int?
    /// True only on a local connection to a daemon whose executable is gone or inside an updater's unpacked copy (#1259):
    /// the app restarts it so launchd starts the installed one. Only `true` is kept (false, malformed -> nil). Added in 174.
    public var staleExecutable: Bool?

    public init(
        protocolVersion: Int, daemonVersion: String, hostID: HostID, snapshot: Snapshot, seq: UInt64, epoch: String? = nil, routes: [String]? = nil,
        unverified: Bool? = nil, lanSubnets: [String]? = nil, minimumPeer: Int? = nil, staleExecutable: Bool? = nil
    ) {
        self.minimumPeer = minimumPeer
        self.staleExecutable = staleExecutable == true ? true : nil
        self.protocolVersion = protocolVersion
        self.daemonVersion = daemonVersion
        self.hostID = hostID
        self.snapshot = snapshot
        self.seq = seq
        self.epoch = epoch
        self.routes = routes
        self.unverified = unverified
        self.lanSubnets = lanSubnets
    }

    private enum CodingKeys: String, CodingKey {
        case protocolVersion, daemonVersion, hostID, snapshot, seq, epoch, routes, unverified, lanSubnets, minimumPeer, staleExecutable
    }

    /// The window the daemon accepts.
    public var window: ProtocolWindow { ProtocolWindow(current: protocolVersion, minimumPeer: minimumPeer) }

    /// One element of a possibly hostile `lanSubnets` array: a non-string becomes nil instead of failing the welcome.
    private struct LenientString: Decodable {
        let value: String?
        init(from decoder: any Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    /// Tolerant: a daemon that predates `seq` decodes as 0, meaning "every event is newer".
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
        daemonVersion = try container.decode(String.self, forKey: .daemonVersion)
        hostID = try container.decode(HostID.self, forKey: .hostID)
        snapshot = try container.decode(Snapshot.self, forKey: .snapshot)
        seq = try container.decodeIfPresent(UInt64.self, forKey: .seq) ?? 0
        epoch = try container.decodeIfPresent(String.self, forKey: .epoch)
        routes = try container.decodeIfPresent([String].self, forKey: .routes)
        unverified = (try? container.decodeIfPresent(Bool.self, forKey: .unverified)) ?? nil
        lanSubnets = ((try? container.decodeIfPresent([LenientString].self, forKey: .lanSubnets)) ?? nil)
            .map { RemoteNetwork.lanSubnets($0.compactMap(\.value)) }
        minimumPeer = ProtocolWindow.floor((try? container.decodeIfPresent(Int.self, forKey: .minimumPeer)) ?? nil)
        staleExecutable = ((try? container.decodeIfPresent(Bool.self, forKey: .staleExecutable)) ?? nil) == true ? true : nil
    }
}

public struct ProjectAddParams: Codable, Hashable, Sendable {
    public var path: String
    /// The space a new project goes to (#1579); nil, or a space that is gone, = the first. A folder already added stays
    /// where it is. Added in 231.
    public var space: SpaceID?
    public init(path: String, space: SpaceID? = nil) {
        self.path = path
        self.space = space
    }
}

/// How the client wants a new session's workspace created. `nil` in `SessionCreateParams` means "project default".
public enum WorkspaceRequest: Codable, Hashable, Sendable {
    case root
    case newWorktree(branch: String?, baseRef: String?)
    case existingWorktree(path: String)
    /// Check out an existing local branch in a new worktree. Added in 37.
    case existingBranch(name: String)
}

public struct SessionCreateParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var name: String
    public var workspace: WorkspaceRequest?
    /// Nil means the project's default account (else the default account).
    public var accountID: AccountID?
    /// The first prompt, sent to the new session's core agent right after creation. Added in 37.
    public var prompt: String?
    /// Let the daemon's one-shot name the session (and its worktree branch) from `prompt`. Added in 37.
    public var autoName: Bool?
    /// The provider the session's agents run with; nil means the project's default (else `claude`). Added in 39.
    public var provider: ProviderID?
    /// The core agent's own settings (`agent.setSettings`'s), applied before its first prompt; nil fields keep the layered
    /// defaults. Added in 117 (#866).
    public var settings: AgentSettings?
    /// The core agent's local id, minted by the client (a UUID, unused in the project): the pending id files were uploaded
    /// under (`AttachmentBeginParams.projectID`). An existing agent with it is `invalidRequest`. Added in 120 (#907, ADR 0021).
    public var agentID: AgentID?
    /// Sent with the first `prompt`, validated like `agent.prompt`'s before any checkout. Added in 120 (#907).
    public var attachments: [PromptAttachment]?
    /// The new session's id, minted by the client (this host's, unused): the client shows and selects the session the moment
    /// its `.creating` event lists it, before the answer. Nil = the daemon mints one. Added in 128.
    public var sessionID: SessionID?
    /// The issue to start on (ADR 0066): wins over the one the daemon reads from `prompt`. Malformed reads as none, never a
    /// failed request. Added in 245 (#1616).
    public var workItem: WorkItem?

    public init(
        projectID: ProjectID, name: String, workspace: WorkspaceRequest?, accountID: AccountID? = nil, prompt: String? = nil, autoName: Bool? = nil,
        provider: ProviderID? = nil, settings: AgentSettings? = nil, agentID: AgentID? = nil, attachments: [PromptAttachment]? = nil,
        sessionID: SessionID? = nil, workItem: WorkItem? = nil
    ) {
        self.workItem = workItem
        self.sessionID = sessionID
        self.projectID = projectID
        self.name = name
        self.workspace = workspace
        self.accountID = accountID
        self.prompt = prompt
        self.autoName = autoName
        self.provider = provider
        self.settings = settings
        self.agentID = agentID
        self.attachments = attachments
    }

    private enum CodingKeys: String, CodingKey {
        case projectID, name, workspace, accountID, prompt, autoName, provider, settings, agentID, attachments, sessionID, workItem
    }

    /// Tolerant: an older client's request has no `accountID`, `prompt`, `autoName`, `provider` or `settings`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectID = try container.decode(ProjectID.self, forKey: .projectID)
        name = try container.decode(String.self, forKey: .name)
        workspace = try container.decodeIfPresent(WorkspaceRequest.self, forKey: .workspace)
        accountID = try container.decodeIfPresent(AccountID.self, forKey: .accountID)
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
        autoName = try container.decodeIfPresent(Bool.self, forKey: .autoName)
        provider = try container.decodeIfPresent(ProviderID.self, forKey: .provider)
        settings = try container.decodeIfPresent(AgentSettings.self, forKey: .settings)
        agentID = try container.decodeIfPresent(AgentID.self, forKey: .agentID)
        attachments = try container.decodeIfPresent([PromptAttachment].self, forKey: .attachments)
        sessionID = try container.decodeIfPresent(SessionID.self, forKey: .sessionID)
        workItem = (try? container.decodeIfPresent(WorkItem.self, forKey: .workItem)) ?? nil
    }
}

/// `session.previewWorkspace`: what `session.create` with the same parameters would make, without making it.
public struct SessionPreviewParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var name: String
    public var workspace: WorkspaceRequest?
    /// The prompt the session would be created with, so the daemon can preview the name it would derive. Added in 37.
    public var prompt: String?

    public init(projectID: ProjectID, name: String, workspace: WorkspaceRequest?, prompt: String? = nil) {
        self.projectID = projectID
        self.name = name
        self.workspace = workspace
        self.prompt = prompt
    }

    private enum CodingKeys: String, CodingKey { case projectID, name, workspace, prompt }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectID = try container.decode(ProjectID.self, forKey: .projectID)
        name = try container.decode(String.self, forKey: .name)
        workspace = try container.decodeIfPresent(WorkspaceRequest.self, forKey: .workspace)
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
    }
}

/// The workspace a `session.create` would make. `branch` (full name, prefix and collision suffix included) and
/// `directoryName` are set only for `.worktree`.
public struct WorkspacePreview: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case root
        case worktree
    }

    public var kind: Kind
    public var branch: String?
    public var directoryName: String?
    /// The session name the daemon would use. Added in 37.
    public var name: String?
    /// True when `name` (and `branch`) come from the prompt rather than the typed name. Added in 37.
    public var autoNamed: Bool?

    public init(kind: Kind, branch: String? = nil, directoryName: String? = nil, name: String? = nil, autoNamed: Bool? = nil) {
        self.kind = kind
        self.branch = branch
        self.directoryName = directoryName
        self.name = name
        self.autoNamed = autoNamed
    }

    private enum CodingKeys: String, CodingKey { case kind, branch, directoryName, name, autoNamed }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        branch = try container.decodeIfPresent(String.self, forKey: .branch)
        directoryName = try container.decodeIfPresent(String.self, forKey: .directoryName)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        autoNamed = try container.decodeIfPresent(Bool.self, forKey: .autoNamed)
    }
}

/// `session.create`'s answer (37): the session always; `promptError` when the first turn couldn't start (the session is kept).
public struct SessionCreated: Codable, Hashable, Sendable {
    public var session: Session
    public var promptError: ProtocolError?
    /// The agent `session.spawn` `asAgent` added to `session` (227, #1454); nil for a new session.
    public var agentID: AgentID?
    public init(session: Session, promptError: ProtocolError? = nil, agentID: AgentID? = nil) {
        self.session = session
        self.promptError = promptError
        self.agentID = agentID
    }
}

/// Where `session.fork` puts the new session. Added in 50 (#147).
public enum ForkWorkspace: Codable, Hashable, Sendable {
    /// The source's workspace: the project root, or the source's worktree (which the fork never owns).
    case same
    /// A new worktree on the new local `branch`, from the source's current HEAD with its uncommitted state copied in.
    case newWorktree(branch: String)
}

/// `session.fork`: a new session in the source's project whose agent continues `agentID`'s conversation up to and
/// including the finished turn holding reply `messageID`; answered with `.sessionCreated` (never a `promptError`).
/// The source is never changed. Added in 50 (#147).
public struct SessionForkParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var agentID: AgentID
    /// The reply's provider message id (Claude's `msg_…`; `AssistantMessage.id`), the same in live and rebuilt rows.
    public var messageID: String
    public var workspace: ForkWorkspace
    public var name: String

    public init(sessionID: SessionID, agentID: AgentID, messageID: String, workspace: ForkWorkspace, name: String) {
        self.sessionID = sessionID
        self.agentID = agentID
        self.messageID = messageID
        self.workspace = workspace
        self.name = name
    }
}

/// `session.rename` (37): only the present fields change. `branch` is for worktree sessions only.
public struct SessionRenameParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var name: String?
    public var branch: String?
    public init(sessionID: SessionID, name: String? = nil, branch: String? = nil) { self.sessionID = sessionID; self.name = name; self.branch = branch }
}

public struct ProjectBranchesParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public init(projectID: ProjectID) { self.projectID = projectID }
}

/// A local branch; `checkedOutIn` is the worktree path holding it (the project folder included), nil when free.
public struct BranchInfo: Codable, Hashable, Sendable {
    public var name: String
    public var checkedOutIn: String?
    public init(name: String, checkedOutIn: String? = nil) { self.name = name; self.checkedOutIn = checkedOutIn }
}

public struct ProjectBranches: Codable, Hashable, Sendable {
    public var branches: [BranchInfo]
    /// What a new worktree starts from by default: `worktrees.baseRef`, else the default branch (`origin/main`).
    public var defaultBase: String
    public init(branches: [BranchInfo], defaultBase: String) { self.branches = branches; self.defaultBase = defaultBase }
}

public struct ProtocolError: Error, Codable, Hashable, Sendable, CustomStringConvertible {
    public enum Code: String, Codable, Hashable, Sendable, CaseIterable {
        case invalidRequest, notFound, gitFailed, workspaceDirty, versionMismatch, internalError, sessionBusy, launchFailed
        case notAGitRepo, turnActive, invalidTint
        case accountLocked, accountUnavailable, accountExists, accountInUse
        case pairingBusy, notPaired
        case invitationInvalid, invitationExpired, invitationUsed, remoteUnavailable, invalidBranchName
        case branchExists, branchCheckedOut
        case providerUnavailable
        /// Added in 39 (#216): the session's worktree directory is gone.
        case worktreeMissing
        /// Added in 42 (#208): the daemon can't read a path (file permissions or macOS privacy protection).
        case permissionDenied
        /// Added in 43 (#228): no provider could resolve the link.
        case previewUnavailable
        /// Added in 48 (#226): a `files.*` path leaves the session's workspace (`..`, an absolute path, or a symlink) and,
        /// from 85 (#474), isn't a path the session's agents touched either.
        case outsideWorkspace
        /// Added in 48 (#226): a remote connection asked for a session's stream (agent, terminal, diff, files) without
        /// joining its topic (`sub session:<id>`) first. Joining and asking again recovers.
        case notSubscribed
        /// Added in 49 (#248): a project config file (`.percolator.json` or `.percolator.local.json`) is unreadable or invalid, so a write would clobber it.
        case configFileInvalid
        /// Added in 50 (#147): `session.fork`'s reply id is in none of the agent's transcripts, or its turn hasn't finished.
        case forkPointNotFound
        /// Added in 147 (#869): the provider no longer has the conversation's own copy (it cleaned up its files), so it
        /// can't be forked; the stored history stays readable.
        case conversationUnavailable
        /// Added in 53 (#130): an upload's `size` is over `AttachmentLimits.maxFileBytes`, or `attachment.read` of a file over `maxReadBytes`.
        case attachmentTooLarge
        /// Added in 53 (#130): the agent's attachment store has no such id (swept, agent removed, never uploaded).
        case attachmentNotFound
        /// Added in 60 (#24): the simulator, Xcode or the needed private capability isn't available.
        case simulatorUnavailable
        /// Added in 60 (#24): the simulator worker crashed twice; `simulator.recover` (a later plan) relaunches it.
        case workerFuse
        /// Added in 68 (#291): the connection doesn't hold the simulator (input, button, rotate, recover, uiTree, text
        /// before its `simulator.attach`, or after its hold was dropped: detach/shutdown/erase elsewhere). Attaching
        /// again and retrying recovers.
        case simulatorNotAttached
        /// Added in 69 (#319): no browser host (not installed, launch failed, crashed or stopped), its crash fuse
        /// tripped, or the host's live-tab limit is reached.
        case browserUnavailable
        /// Added in 69 (#319): a person took the tab over since the agent's last call; re-read the page, then retry.
        case browserTaken
        /// Added in 261 (#1680): the person holds the tab, so an agent can read it but not act on it until they hand it back.
        case browserHeld
        /// Added in 77 (#321): the person denied this site for the project (or answered deny); the agent must not retry it.
        case siteDenied
        /// Added in 77 (#321): the site needs the person's approval and none could be asked (no viewing client) or it timed out.
        case approvalRequired
        /// Added in 85 (#457): `agent.setProvider` on an agent whose conversation started; a conversation can't move
        /// between providers.
        case conversationStarted
        /// Added in 86 (#474): `files.readRange` of a file over `FileChunk.maxFileBytes`.
        case fileTooLarge
        /// Added in 87 (#488, ADR 0005): a person-only request from a client that isn't the person, and no person can be
        /// asked (a `.tool` connection, an answer to an approval, or no person has ever connected or paired).
        case personRequired
        /// Added in 87 (#488, ADR 0005): the person denied the request's `person.approval`, it expired, or the asker
        /// disconnected first.
        case personDenied
        /// Added in 96 (#524, ADR 0007): this source's last pairing was denied, expired or dropped; it may ask again
        /// once its cooldown ends.
        case pairingPaused
        /// Added in 98 (#656): `session.archive` removing an owned worktree whose branch (Percolator's) has commits merged
        /// neither into the project's `HEAD` nor into the base's upstream; `force` deletes the branch anyway. Until 98
        /// this was `workspaceDirty`, which now means uncommitted changes only.
        case branchUnmerged
        /// Added in 114 (#836): an `ifIdle` `session.archive` of a session with work running (a working agent, a
        /// background task, a terminal's job); `stopWork` (or `force`) archives anyway.
        case workRunning
        /// Added in 158 (#1125): a `push.register` whose `relay` isn't in the host's `push.relays`; nothing was stored.
        case pushRelayNotAllowed
        /// Added in 159 (#1120): `session.report` of `done` while the session's checkout still has work the person would have
        /// to finish (uncommitted changes, commits on neither the base branch nor a remote); the message counts them.
        /// Reporting `handoff` instead, or `done` again with `confirm`, stores it.
        case reportUnconfirmed
        /// Added in 163 (#1142, ADR 0036): a request whose method this daemon doesn't know (a newer client that missed a
        /// `ProtocolFeature` gate), or one a client refused to send because the peer predates it. Not retryable.
        case unsupported
        /// Added in 170 (#1175): `editor.saveCopy` to a path that already exists; sending it again with `replace` (the
        /// person confirmed) overwrites it.
        case fileExists
        /// Added in 175 (#1268): `session.archive` without `children` of a session with unfinished children (attached, not
        /// archived, not reported done/failed/handoff); `ProtocolError.children` lists them. Resend with `children`.
        case hasChildren
        /// Added in 175 (#1268): `children: archive` where some child would lose work (an unmerged branch, uncommitted
        /// changes); `ProtocolError.children` lists them with their losses. `forceChildren` archives them anyway.
        case childrenWouldLoseWork
        /// Added in 235 (#1591, ADR 0061): `session.archive` of a session with work in the merge queue; `force` doesn't
        /// override it. `removeFromQueue` takes it out first, unless its push started. With `children: archive` and a
        /// child's work queued, `ProtocolError.children` lists those.
        case sessionQueued
        /// Added in 202 (#1416, ADR 0050): no panel of that name is defined in the session's scope (bundled, host or its
        /// project), or it was removed.
        case panelNotFound
        /// Added in 202 (#1416, ADR 0050): a project panel whose folder the person hasn't approved, or changed since.
        case panelUntrusted
        /// Added in 207 (#1424): a click's verb (or pick) that the tab's last good tree no longer carries: the panel
        /// changed under the click, which the person redoes on what it shows now.
        case panelActionGone
        /// Added in 277 (#368): `project.create` with git on a host whose git has no `user.name` or `user.email`; nothing was
        /// created.
        case gitIdentityMissing

        /// Tolerant: a code from a newer peer decodes as `internalError` instead of failing the whole envelope.
        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Code(rawValue: raw) ?? .internalError
        }
    }

    public var code: Code
    public var message: String
    /// Added in 26; only with `code == .versionMismatch`.
    public var mismatch: VersionMismatch?
    /// Added in 175 (#1268); only with `hasChildren`, `childrenWouldLoseWork` and `sessionQueued`: the children the refusal is about.
    /// Malformed reads nil.
    public var children: [ArchiveChild]?

    public init(code: Code, message: String, mismatch: VersionMismatch? = nil, children: [ArchiveChild]? = nil) {
        self.code = code
        self.message = message
        self.mismatch = mismatch
        self.children = children
    }

    private enum CodingKeys: String, CodingKey { case code, message, mismatch, children }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(Code.self, forKey: .code)
        message = try container.decode(String.self, forKey: .message)
        // Tolerant: a malformed or unknown-shaped field never fails the envelope.
        mismatch = (try? container.decodeIfPresent(VersionMismatch.self, forKey: .mismatch)) ?? nil
        children = (try? container.decodeIfPresent([ArchiveChild].self, forKey: .children)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        try container.encode(message, forKey: .message)
        try container.encodeIfPresent(mismatch, forKey: .mismatch)
        try container.encodeIfPresent(children, forKey: .children)
    }

    public var description: String { "\(code.rawValue): \(message)" }
}

/// What a daemon says about itself when it refuses a client over `ProtocolVersion`.
public struct VersionMismatch: Codable, Hashable, Sendable {
    public var daemonVersion: String
    public var protocolVersion: Int
    /// Local socket only; nil from a remote listener or an older daemon.
    public var runningTerminals: Int?
    public var busyAgents: Int?
    /// Running background tasks (`LiveWork.backgroundTasks`), local socket only; nil from a remote listener or a daemon
    /// before 173 (#1253). Negative or malformed reads nil.
    public var backgroundTasks: Int?
    /// The drain under way (`Hello.restartWhenIdle`, or one started otherwise); local socket only; nil when none or from
    /// a daemon that predates it, and when it doesn't decode. Added in 89 (#494, ADR 0006).
    public var drain: DaemonDrain?
    /// The oldest peer protocol the daemon accepts (`ProtocolVersion.minimumPeer`); nil from a daemon that predates it,
    /// which accepts only its own `protocolVersion`. Malformed or < 1 reads nil. Added in 163 (#1142, ADR 0036).
    public var minimumPeer: Int?

    public init(
        daemonVersion: String, protocolVersion: Int, runningTerminals: Int? = nil, busyAgents: Int? = nil, backgroundTasks: Int? = nil,
        drain: DaemonDrain? = nil, minimumPeer: Int? = nil
    ) {
        self.daemonVersion = daemonVersion
        self.protocolVersion = protocolVersion
        self.runningTerminals = runningTerminals
        self.busyAgents = busyAgents
        self.backgroundTasks = backgroundTasks
        self.drain = drain
        self.minimumPeer = minimumPeer
    }

    private enum CodingKeys: String, CodingKey { case daemonVersion, protocolVersion, runningTerminals, busyAgents, backgroundTasks, drain, minimumPeer }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        daemonVersion = try c.decode(String.self, forKey: .daemonVersion)
        protocolVersion = try c.decode(Int.self, forKey: .protocolVersion)
        runningTerminals = Self.count(c, .runningTerminals)
        busyAgents = Self.count(c, .busyAgents)
        backgroundTasks = Self.count(c, .backgroundTasks)
        drain = (try? c.decodeIfPresent(DaemonDrain.self, forKey: .drain)) ?? nil
        minimumPeer = ProtocolWindow.floor((try? c.decodeIfPresent(Int.self, forKey: .minimumPeer)) ?? nil)
    }

    /// The window this daemon accepts.
    public var window: ProtocolWindow { ProtocolWindow(current: protocolVersion, minimumPeer: minimumPeer) }

    /// A negative or wrong-typed count is unknown, not an error.
    private static func count(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
        ((try? c.decodeIfPresent(Int.self, forKey: key)) ?? nil).flatMap { $0 >= 0 ? $0 : nil }
    }
}

public struct AgentPromptParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var text: String
    /// Added in 53 (#130). ≤ `AttachmentLimits.maxPerPrompt`, numbers unique; `text` may be empty when present.
    public var attachments: [PromptAttachment]?
    /// Added in 133 (#930): the pending request the person saw when they typed this. While it is still pending, the daemon
    /// interrupts the turn, denies every pending request and sends this as the next turn; otherwise a plain prompt.
    public var declining: String?
    /// Added in 216 (#1512): where it goes while a turn runs; nil (an older client) queues it for after the turn.
    public var delivery: PromptDelivery?

    public init(
        agentID: AgentID, text: String, attachments: [PromptAttachment]? = nil, declining: String? = nil, delivery: PromptDelivery? = nil
    ) {
        self.agentID = agentID
        self.text = text
        self.attachments = attachments
        self.declining = declining
        self.delivery = delivery
    }

    private enum CodingKeys: String, CodingKey { case agentID, text, attachments, declining, delivery }

    /// An unknown `delivery` reads as nil, so the message queues instead of failing the request.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = try container.decode(AgentID.self, forKey: .agentID)
        text = try container.decode(String.self, forKey: .text)
        attachments = try container.decodeIfPresent([PromptAttachment].self, forKey: .attachments)
        declining = try container.decodeIfPresent(String.self, forKey: .declining)
        delivery = (try? container.decodeIfPresent(PromptDelivery.self, forKey: .delivery)) ?? nil
    }
}

/// Params for requests that only name an agent (`agent.interrupt`, `agent.subscribe`, `agent.unsubscribe`).
public struct AgentTarget: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public init(agentID: AgentID) { self.agentID = agentID }
}

/// `agent.setProvider` (85, #457): the agent's new provider; a started conversation is refused `conversationStarted`.
/// `clearConversation` (85-116: a project home's clear-and-switch) is still on the wire but ignored since 117 (#893;
/// #900 decides what it becomes).
public struct AgentSetProviderParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var provider: ProviderID
    public var clearConversation: Bool

    public init(agentID: AgentID, provider: ProviderID, clearConversation: Bool = false) {
        self.agentID = agentID
        self.provider = provider
        self.clearConversation = clearConversation
    }

    private enum CodingKeys: String, CodingKey { case agentID, provider, clearConversation }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = try container.decode(AgentID.self, forKey: .agentID)
        provider = try container.decode(ProviderID.self, forKey: .provider)
        clearConversation = try container.decodeIfPresent(Bool.self, forKey: .clearConversation) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(agentID, forKey: .agentID)
        try container.encode(provider, forKey: .provider)
        if clearConversation { try container.encode(true, forKey: .clearConversation) }
    }
}

/// The user's answer to a `PermissionRequest`.
public enum PermissionDecision: Codable, Hashable, Sendable {
    case allow
    case deny(message: String?)
    /// Answers to an `AskUserQuestion` request (83, #407; replaces `answer([String: String])`), one per question.
    case answers([QuestionAnswer])
}

public struct AgentRespondParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var requestID: String
    public var decision: PermissionDecision

    public init(agentID: AgentID, requestID: String, decision: PermissionDecision) {
        self.agentID = agentID
        self.requestID = requestID
        self.decision = decision
    }
}

/// An agent's conversation as of stream position `seq`; the stream continues with `seq + 1`. The daemon sends the newest
/// items that fit its byte budget: `firstIndex` is their absolute position and `hasMore` says older items exist
/// (`agent.history` pages them in).
public struct ConversationSnapshot: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var conversation: Conversation
    public var seq: UInt64
    public var hasMore: Bool

    /// Absolute index of `conversation.items[0]`; on the wire as `firstIndex`, in memory as `conversation.baseIndex`.
    public var firstIndex: Int { conversation.baseIndex }
    /// The turn the window starts inside; in memory as `conversation.cutTurn`. Added in 242 (#1610).
    public var cutTurn: CutTurn? { conversation.cutTurn }

    public init(agentID: AgentID, conversation: Conversation, seq: UInt64, hasMore: Bool = false) {
        self.agentID = agentID
        self.conversation = conversation
        self.seq = seq
        self.hasMore = hasMore
    }

    private enum CodingKeys: String, CodingKey { case agentID, conversation, seq, firstIndex, hasMore, cutTurn }

    /// Tolerant: a snapshot without `firstIndex`/`hasMore` is the whole conversation.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = try container.decode(AgentID.self, forKey: .agentID)
        conversation = try container.decode(Conversation.self, forKey: .conversation)
        seq = try container.decode(UInt64.self, forKey: .seq)
        conversation.baseIndex = try container.decodeIfPresent(Int.self, forKey: .firstIndex) ?? 0
        conversation.cutTurn = (try? container.decodeIfPresent(CutTurn.self, forKey: .cutTurn)) ?? nil
        hasMore = try container.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(agentID, forKey: .agentID)
        try container.encode(conversation, forKey: .conversation)
        try container.encode(seq, forKey: .seq)
        try container.encode(firstIndex, forKey: .firstIndex)
        try container.encode(hasMore, forKey: .hasMore)
        try container.encodeIfPresent(cutTurn, forKey: .cutTurn)
    }
}

/// `agent.history`: the items just before absolute index `before` (a client passes its `Conversation.baseIndex`).
public struct AgentHistoryParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var before: Int
    /// Most items to return; nil means the daemon's default. Pages are also cut to the daemon's byte budget.
    public var limit: Int?
    /// Larger tool results may come as markers (`ToolResult.leftOut`). Not on the wire: the daemon sets it for a peer that
    /// knows them (`ProtocolVersion.toolResultsOnDemand`).
    public var leavesOutResults = false

    public init(agentID: AgentID, before: Int, limit: Int?) {
        self.agentID = agentID
        self.before = before
        self.limit = limit
    }

    private enum CodingKeys: String, CodingKey { case agentID, before, limit }
}

/// One page of older conversation items: `items[0]` is at absolute index `firstIndex`, and the page ends just before
/// the requested `before`.
public struct AgentHistoryPage: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var firstIndex: Int
    public var items: [ConversationItem]
    /// Results of the tool calls in `items` (results live beside items, keyed by tool-use ID).
    public var toolResults: [String: ToolResult]
    /// Items older than `firstIndex` exist.
    public var hasMore: Bool
    /// The turn the page starts inside, when its prompt is older. Added in 242 (#1610).
    public var cutTurn: CutTurn?

    public init(
        agentID: AgentID, firstIndex: Int, items: [ConversationItem], toolResults: [String: ToolResult], hasMore: Bool,
        cutTurn: CutTurn? = nil
    ) {
        self.agentID = agentID
        self.firstIndex = firstIndex
        self.items = items
        self.toolResults = toolResults
        self.hasMore = hasMore
        self.cutTurn = cutTurn
    }

    private enum CodingKeys: String, CodingKey { case agentID, firstIndex, items, toolResults, hasMore, cutTurn }

    /// Tolerant: missing results or `hasMore` decode as none and false.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = try container.decode(AgentID.self, forKey: .agentID)
        firstIndex = try container.decode(Int.self, forKey: .firstIndex)
        items = try container.decodeIfPresent([ConversationItem].self, forKey: .items) ?? []
        toolResults = try container.decodeIfPresent([String: ToolResult].self, forKey: .toolResults) ?? [:]
        hasMore = try container.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        cutTurn = (try? container.decodeIfPresent(CutTurn.self, forKey: .cutTurn)) ?? nil
    }
}

/// `session.markSeen`: a client is showing `agentID` (225, #1454); nil is every agent of the session. A malformed `agentID`
/// fails the request: it never reads as every agent.
public struct SessionSeenParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var agentID: AgentID?

    public init(sessionID: SessionID, agentID: AgentID? = nil) {
        self.sessionID = sessionID
        self.agentID = agentID
    }
}

/// Params for requests that only name a session (`diff.subscribe`, `diff.unsubscribe`).
public struct SessionTarget: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public init(sessionID: SessionID) { self.sessionID = sessionID }
}

public struct DiffFileParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var path: String
    /// Which live diff (nil = `session`). Added in 166 (#1154).
    public var scope: DiffScope?
    /// A commit from the session's `commits` instead of a live diff; never with `scope`. Added in 166 (#1154).
    public var commit: String?

    public init(sessionID: SessionID, path: String, scope: DiffScope? = nil, commit: String? = nil) {
        self.sessionID = sessionID
        self.path = path
        self.scope = scope
        self.commit = commit
    }

    private enum CodingKeys: String, CodingKey { case sessionID, path, scope, commit }

    /// Strict: an unknown scope, a malformed commit id or both set fail the request.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        path = try container.decode(String.self, forKey: .path)
        scope = try container.decodeIfPresent(DiffScope.self, forKey: .scope)
        commit = try container.decodeDiffCommit(forKey: .commit)
        guard scope == nil || commit == nil else {
            throw DecodingError.dataCorruptedError(forKey: .commit, in: container, debugDescription: "A scope or a commit, not both")
        }
    }
}

/// `project.rename`: the project's display name (trimmed, non-empty). Added in 38.
public struct ProjectRenameParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var name: String

    public init(projectID: ProjectID, name: String) {
        self.projectID = projectID
        self.name = name
    }
}

/// `project.remove` (#242, protocol 45): stops the project's work and forgets it (state, archived history); the project
/// folder is never touched. `removeWorktrees` also deletes the worktrees Percolator made that are clean and (when it made
/// the branch) merged; the others are kept and reported. Without `force`, live work (a running terminal, a working or
/// waiting agent) refuses it with `sessionBusy`.
public struct ProjectRemoveParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var removeWorktrees: Bool
    public var force: Bool

    public init(projectID: ProjectID, removeWorktrees: Bool, force: Bool) {
        self.projectID = projectID
        self.removeWorktrees = removeWorktrees
        self.force = force
    }
}

/// An owned worktree `project.remove` left on disk, and why.
public struct KeptWorktree: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Hashable, Sendable {
        /// Uncommitted changes (also: git failed while removing it).
        case dirty
        /// Its branch (Percolator's) has commits not merged into the base.
        case unmerged
    }

    public var path: String
    public var reason: Reason

    public init(path: String, reason: Reason) {
        self.path = path
        self.reason = reason
    }
}

/// `project.remove`'s answer: the project is gone; `keptWorktrees` are the owned worktrees left on disk.
public struct ProjectRemoval: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var keptWorktrees: [KeptWorktree]

    public init(projectID: ProjectID, keptWorktrees: [KeptWorktree]) {
        self.projectID = projectID
        self.keptWorktrees = keptWorktrees
    }
}

/// The `project.removed` event: the project and its sessions are gone (a `sidebar` event follows). Added in 42.
public struct ProjectRemoved: Codable, Hashable, Sendable {
    public var projectID: ProjectID

    public init(projectID: ProjectID) { self.projectID = projectID }
}

/// The `agent.context` event (#630): an agent's context usage changed. Sent in place of `session.upserted` for that
/// change (several per second while a turn streams); the stored `Agent.context` carries the same value from the next
/// upsert or Welcome on. Added in 101.
public struct AgentContext: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var agentID: AgentID
    public var context: ContextUsage

    public init(sessionID: SessionID, agentID: AgentID, context: ContextUsage) {
        self.sessionID = sessionID
        self.agentID = agentID
        self.context = context
    }
}

/// The `session.removed` event (#667): a session shown as `.creating` whose workspace couldn't be made is gone (a
/// `sidebar` event follows when the layout changed). Added in 100.
public struct SessionRemoved: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var projectID: ProjectID

    public init(sessionID: SessionID, projectID: ProjectID) {
        self.sessionID = sessionID
        self.projectID = projectID
    }
}

/// `account.create`: registers a new account (a config directory) under this label.
public struct AccountCreateParams: Codable, Hashable, Sendable {
    public var label: String
    /// Whose account this is; nil is Claude. Added in 39 (#221).
    public var provider: ProviderID?

    public init(label: String, provider: ProviderID? = nil) {
        self.label = label
        self.provider = provider
    }
}

public struct AccountRenameParams: Codable, Hashable, Sendable {
    public var accountID: AccountID
    public var label: String

    public init(accountID: AccountID, label: String) {
        self.accountID = accountID
        self.label = label
    }
}

public struct AccountRemoveParams: Codable, Hashable, Sendable {
    public var accountID: AccountID
    public var force: Bool

    public init(accountID: AccountID, force: Bool) {
        self.accountID = accountID
        self.force = force
    }
}

/// Params for requests and events that only name an account (`account.refresh`, `account.loginCancel`, the `account.loginNeedsCode` event).
public struct AccountTarget: Codable, Hashable, Sendable {
    public var accountID: AccountID
    public init(accountID: AccountID) { self.accountID = accountID }
}

/// `account.login`: signs `accountID` in through the browser; the answer is Claude's sign-in link. `isNewAccount`: the
/// client created the account for this sign-in, so the daemon removes it if the sign-in fails, is cancelled or the
/// client's connection ends first (only while the account has never signed in and no session uses it).
public struct AccountLoginParams: Codable, Hashable, Sendable {
    public var accountID: AccountID
    public var isNewAccount: Bool

    public init(accountID: AccountID, isNewAccount: Bool) {
        self.accountID = accountID
        self.isNewAccount = isNewAccount
    }

    private enum CodingKeys: String, CodingKey { case accountID, isNewAccount }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try container.decode(AccountID.self, forKey: .accountID)
        isNewAccount = try container.decodeIfPresent(Bool.self, forKey: .isNewAccount) ?? false
    }
}

/// `account.loginSubmitCode`: the code Claude's sign-in page showed, for a sign-in that asked for it to be pasted
/// (`account.loginNeedsCode`).
public struct AccountLoginCodeParams: Codable, Hashable, Sendable {
    public var accountID: AccountID
    public var code: String

    public init(accountID: AccountID, code: String) {
        self.accountID = accountID
        self.code = code
    }
}

/// The `account.loginResult` event: how a browser sign-in that handed out its link ended. Never sent for one that was
/// cancelled, replaced, removed with its account or stopped by a daemon shutdown.
public struct AccountLoginResult: Codable, Hashable, Sendable {
    public var accountID: AccountID
    public var ok: Bool
    /// Why it failed (the CLI's last lines, or its exit status); nil when `ok`.
    public var error: String?

    public init(accountID: AccountID, ok: Bool, error: String? = nil) {
        self.accountID = accountID
        self.ok = ok
        self.error = error
    }
}

/// `session.setAccount`: nil goes back to the default account. `restart` (protocol 41) allows switching an agent that
/// already has a conversation: it is cleared first (as `agent.clear`), then the pin changes. `agentID` (225, #1454) names
/// the agent; nil is the session's only one (a session with several refuses it, `invalidRequest`).
public struct SetAccountParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var accountID: AccountID?
    public var restart: Bool?
    public var agentID: AgentID?

    public init(sessionID: SessionID, accountID: AccountID?, restart: Bool? = nil, agentID: AgentID? = nil) {
        self.sessionID = sessionID
        self.accountID = accountID
        self.restart = restart
        self.agentID = agentID
    }
}

/// `project.setDefaultAccount`: nil clears the project's default.
public struct SetProjectAccountParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var accountID: AccountID?

    public init(projectID: ProjectID, accountID: AccountID?) {
        self.projectID = projectID
        self.accountID = accountID
    }
}

/// `project.setDefault`: the provider and account new sessions in the project start with unless they ask for others, set
/// together. `provider` nil is Claude (the project stores none); `accountID` nil inherits the provider's global default
/// account, `default` / `default:<provider>` is that provider's System account, anything else a registered account of the
/// provider. Added in 39 (#231).
public struct SetProjectDefaultParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var provider: ProviderID?
    public var accountID: AccountID?

    public init(projectID: ProjectID, provider: ProviderID? = nil, accountID: AccountID? = nil) {
        self.projectID = projectID
        self.provider = provider
        self.accountID = accountID
    }
}

/// `account.setDefault`: the host-wide default account; nil is the Default account. Answers `DefaultAccount`. Added in 33.
public struct SetDefaultAccountParams: Codable, Hashable, Sendable {
    public var accountID: AccountID?
    /// Whose default changes; nil is Claude. Added in 39 (#221).
    public var provider: ProviderID?

    public init(accountID: AccountID?, provider: ProviderID? = nil) {
        self.accountID = accountID
        self.provider = provider
    }
}

/// The host-wide default account (the `defaultAccount` result and the `accounts.default` event). Added in 33.
public struct DefaultAccount: Codable, Hashable, Sendable {
    /// nil is the Default account.
    public var accountID: AccountID?
    /// Whose default this is; nil is Claude (and what a daemon that predates it sends). Added in 39 (#221).
    public var provider: ProviderID?

    public init(accountID: AccountID?, provider: ProviderID? = nil) {
        self.accountID = accountID
        self.provider = provider
    }
}
