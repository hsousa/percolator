import Foundation

extension CodingUserInfoKey {
    /// `true` makes `SpawnPlanItem.encode` write its persistence-only `request` (an implicit item's full spawn request,
    /// up to 64 KiB of prompt). Set only by the daemon's sessions-file writer, never on the wire (#1069).
    public static let persistsSpawnRequests = CodingUserInfoKey(rawValue: "persistsSpawnRequests")!
}

/// Whether agent-started sessions need the person's approval (ADR 0032, #1069). Host `sessions.planApproval`, a project's
/// `Project.planApproval` override, or a session's `spawnGrant`: the most specific wins. Added in 152.
public enum PlanApproval: String, Codable, Hashable, Sendable, CaseIterable {
    /// Each plan raises a card the person answers (default).
    case ask
    /// Plans are approved at once; the plan shows as an info row in the transcript.
    case allow
}

/// Where a planned child works.
public enum SpawnWorkspaceKind: String, Codable, Hashable, Sendable {
    /// A new worktree (a non-git project's children always work in the root).
    case worktree
    case root
    /// No new session: an agent in the asking session itself, sharing its checkout (227, #1454, ADR 0056).
    case session
}

/// Whether the agent says it will run a plan's sessions at once or one after another: shown, never enforced.
public enum SpawnPlanMode: String, Codable, Hashable, Sendable {
    case parallel, sequential
}

/// One session a plan announces. `title`/`purpose` are the agent's words (display only, daemon-cleaned and cut).
/// `provider`/`model`/`workspace` are enforced: a `session.spawn` spends the first unspent item they match.
public struct SpawnPlanItem: Codable, Hashable, Sendable, Identifiable {
    public static let maxTitleLength = 120
    public static let maxPurposeLength = 400

    public var id: String
    public var title: String
    public var purpose: String
    /// Nil = the parent's provider.
    public var provider: ProviderID?
    /// Nil = the host default.
    public var model: String?
    public var workspace: SpawnWorkspaceKind
    /// The project the child works in when it isn't the parent's (160, #1132, ADR 0034); nil = the parent's project.
    public var projectID: ProjectID?
    /// The child that spent this item (for an agent item, the asking session itself); nil while unspent.
    public var childID: SessionID?
    /// An implicit item's (a `session.spawn` with no plan item to spend) full request, kept so the daemon can start it on
    /// Allow. Persistence only: decoded, encoded only under `persistsSpawnRequests`; clients see `promptExcerpt`.
    public var request: SessionSpawnParams?
    /// An implicit item's prompt as the person sees it (whitespace collapsed, cut at `maxPurposeLength`); nil for a declared item.
    public var promptExcerpt: String?
    /// The agent an implicit item was asked by (225, #1454); nil for a declared item and from before.
    public var agentID: AgentID?

    public init(
        id: String, title: String, purpose: String, provider: ProviderID? = nil, model: String? = nil,
        workspace: SpawnWorkspaceKind = .worktree, projectID: ProjectID? = nil, childID: SessionID? = nil, request: SessionSpawnParams? = nil,
        promptExcerpt: String? = nil, agentID: AgentID? = nil
    ) {
        self.id = id
        self.title = title
        self.purpose = purpose
        self.provider = provider
        self.model = model
        self.workspace = workspace
        self.projectID = projectID
        self.childID = childID
        self.request = request
        self.promptExcerpt = promptExcerpt
        self.agentID = agentID
    }

    public var isSpent: Bool { childID != nil }
    /// An item the daemon starts itself on Allow (it carries the agent's request).
    public var isImplicit: Bool { request != nil }
    /// An agent in the asking session, not a session of its own.
    public var isAgent: Bool { workspace == .session }

    private enum CodingKeys: String, CodingKey { case id, title, purpose, provider, model, workspace, projectID, childID, request, promptExcerpt, agentID }

    /// Tolerant optionals (malformed -> nil); an unknown `workspace` reads `worktree`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        purpose = (try? container.decodeIfPresent(String.self, forKey: .purpose)) ?? ""
        provider = (try? container.decodeIfPresent(ProviderID.self, forKey: .provider)) ?? nil
        model = (try? container.decodeIfPresent(String.self, forKey: .model)) ?? nil
        workspace = (try? container.decodeIfPresent(SpawnWorkspaceKind.self, forKey: .workspace)) ?? .worktree
        projectID = (try? container.decodeIfPresent(ProjectID.self, forKey: .projectID)) ?? nil
        childID = (try? container.decodeIfPresent(SessionID.self, forKey: .childID)) ?? nil
        request = (try? container.decodeIfPresent(SessionSpawnParams.self, forKey: .request)) ?? nil
        promptExcerpt = (try? container.decodeIfPresent(String.self, forKey: .promptExcerpt)) ?? nil
        agentID = (try? container.decodeIfPresent(AgentID.self, forKey: .agentID)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(purpose, forKey: .purpose)
        try container.encodeIfPresent(provider, forKey: .provider)
        try container.encodeIfPresent(model, forKey: .model)
        try container.encode(workspace, forKey: .workspace)
        try container.encodeIfPresent(projectID, forKey: .projectID)
        try container.encodeIfPresent(childID, forKey: .childID)
        try container.encodeIfPresent(promptExcerpt, forKey: .promptExcerpt)
        try container.encodeIfPresent(agentID, forKey: .agentID)
        if encoder.userInfo[.persistsSpawnRequests] as? Bool == true {
            try container.encodeIfPresent(request, forKey: .request)
        }
    }
}

/// A plan's state: `pending` shows a card (no expiry), `approved` lets its unspent items start unasked.
public enum SpawnPlanState: String, Codable, Hashable, Sendable {
    case pending, approved
}

/// Who approved a plan: the person's Allow, or the `allow` policy.
public enum SpawnPlanApprover: String, Codable, Hashable, Sendable {
    case person, policy
}

/// `Session.plan` (152, ADR 0032, #1069): the sessions this session's agent said it will start. One per session: a new
/// declared plan replaces it; a `session.spawn` with no item to spend adds an implicit item to a pending plan (or opens
/// one). Ends when every item is spent, the person denies or revokes it, or the session is archived.
public struct SpawnPlan: Codable, Hashable, Sendable, Identifiable {
    /// Most items a plan holds (the live-children cap's ceiling).
    public static let maxItems = 50
    public static let maxSummaryLength = 400

    public var id: String
    /// The agent's one-line summary (display only, daemon-cleaned); "" for a plan of implicit items only.
    public var summary: String
    public var mode: SpawnPlanMode
    public var items: [SpawnPlanItem]
    public var state: SpawnPlanState
    /// Set once approved.
    public var approvedBy: SpawnPlanApprover?
    public var requestedAt: Date
    /// The agent that declared the plan (for one of implicit items only, that asked first): an item's nil provider is its own,
    /// and it hears the answer. Nil from before 225 (#1454).
    public var agentID: AgentID?

    public init(
        id: String, summary: String, mode: SpawnPlanMode = .sequential, items: [SpawnPlanItem], state: SpawnPlanState = .pending,
        approvedBy: SpawnPlanApprover? = nil, requestedAt: Date, agentID: AgentID? = nil
    ) {
        self.id = id
        self.summary = summary
        self.mode = mode
        self.items = items
        self.state = state
        self.approvedBy = approvedBy
        self.requestedAt = requestedAt
        self.agentID = agentID
    }

    public var isPending: Bool { state == .pending }
    public var unspentItems: [SpawnPlanItem] { items.filter { !$0.isSpent } }
    public var isSpent: Bool { !items.isEmpty && items.allSatisfy(\.isSpent) }

    private enum CodingKeys: String, CodingKey { case id, summary, mode, items, state, approvedBy, requestedAt, agentID }

    /// `id`, `items`, `state` and `requestedAt` required (else the plan is dropped by `Session`); items lossy (a bad item
    /// is dropped alone, more than `maxItems` cut); unknown `mode` reads `sequential`, `approvedBy` malformed nil.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        summary = (try? container.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        mode = (try? container.decodeIfPresent(SpawnPlanMode.self, forKey: .mode)) ?? .sequential
        items = Array(try container.decode([LossyPlanItem].self, forKey: .items).compactMap(\.item).prefix(Self.maxItems))
        state = try container.decode(SpawnPlanState.self, forKey: .state)
        approvedBy = (try? container.decodeIfPresent(SpawnPlanApprover.self, forKey: .approvedBy)) ?? nil
        requestedAt = try container.decode(Date.self, forKey: .requestedAt)
        agentID = (try? container.decodeIfPresent(AgentID.self, forKey: .agentID)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(summary, forKey: .summary)
        try container.encode(mode, forKey: .mode)
        try container.encode(items, forKey: .items)
        try container.encode(state, forKey: .state)
        try container.encodeIfPresent(approvedBy, forKey: .approvedBy)
        try container.encode(requestedAt, forKey: .requestedAt)
        try container.encodeIfPresent(agentID, forKey: .agentID)
    }
}

private struct LossyPlanItem: Decodable {
    var item: SpawnPlanItem?
    init(from decoder: any Decoder) throws { item = try? SpawnPlanItem(from: decoder) }
}

/// One item of `session.plan`, as the agent declares it.
public struct SpawnPlanDraftItem: Codable, Hashable, Sendable {
    public var title: String
    public var purpose: String
    public var provider: ProviderID?
    public var model: String?
    /// Work in the project root instead of a new worktree.
    public var projectRoot: Bool?
    /// Another project added on this host for the child (160, #1132, ADR 0034); nil = the parent's.
    public var projectID: ProjectID?
    /// An agent in the asking session, sharing its checkout, instead of a new session (227, #1454).
    public var asAgent: Bool?

    public init(
        title: String, purpose: String, provider: ProviderID? = nil, model: String? = nil, projectRoot: Bool? = nil, projectID: ProjectID? = nil,
        asAgent: Bool? = nil
    ) {
        self.asAgent = asAgent
        self.title = title
        self.purpose = purpose
        self.provider = provider
        self.model = model
        self.projectRoot = projectRoot
        self.projectID = projectID
    }
}

/// `session.plan` (152, #1069): tool connections only. The calling session's agent declares the sessions it will start;
/// answered with `.spawnPlan` at once (`pending` until the person answers; `approved` under the `allow` policy). Strict:
/// 1...`SpawnPlan.maxItems` items, a blank title fails the request.
public struct SessionPlanParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var summary: String
    public var mode: SpawnPlanMode
    public var items: [SpawnPlanDraftItem]

    public init(sessionID: SessionID, summary: String, mode: SpawnPlanMode, items: [SpawnPlanDraftItem]) {
        self.sessionID = sessionID
        self.summary = summary
        self.mode = mode
        self.items = items
    }
}

/// `session.spawn` (123, #699): tool connections only. The calling session's agent asks for a child session; answered with
/// `.sessionCreated` when an approved plan item (or the `allow` policy) covers it, else `.spawnPending` at once (152,
/// #1069: the child starts on the person's Allow; the agent hears of it in a later turn).
public struct SessionSpawnParams: Codable, Hashable, Sendable {
    /// Longest `prompt` accepted, in UTF-8 bytes.
    public static let maxPromptBytes = 64 * 1024
    /// Longest `completion` accepted, in UTF-8 bytes (133, #943).
    public static let maxCompletionBytes = 1024

    public var sessionID: SessionID
    public var prompt: String
    /// Branch the child's worktree starts from; nil = the project's default branch.
    public var base: String?
    /// Work in the project root instead of a new worktree.
    public var projectRoot: Bool?
    /// Provider for the child; nil = the parent's.
    public var provider: ProviderID?
    /// Model and effort for the child (132, #938), validated against the child's provider like the status bar's picks;
    /// nil = the host default (never the parent's).
    public var model: String?
    public var effort: String?
    /// What the parent wants back when the child is done (133, #943): the daemon tells the child to include it in its
    /// `session_report`. Optional; malformed or blank decodes nil.
    public var completion: String?
    /// Another project added on this host for the child (160, #1132, ADR 0034); nil = the parent's. `base` resolves in its repo.
    public var projectID: ProjectID?
    /// Add an agent to the asking session, sharing its checkout, instead of starting a session (227, #1454, ADR 0056): `base`,
    /// `projectRoot` and `projectID` are refused with it.
    public var asAgent: Bool?
    /// What the added agent is for, in a few words (246, #1621): its automatic name. Only with `asAgent`; malformed or
    /// blank decodes nil.
    public var name: String?

    public init(
        sessionID: SessionID, prompt: String, base: String? = nil, projectRoot: Bool? = nil, provider: ProviderID? = nil,
        model: String? = nil, effort: String? = nil, completion: String? = nil, projectID: ProjectID? = nil, asAgent: Bool? = nil,
        name: String? = nil
    ) {
        self.name = name
        self.asAgent = asAgent
        self.projectID = projectID
        self.sessionID = sessionID
        self.prompt = prompt
        self.base = base
        self.projectRoot = projectRoot
        self.provider = provider
        self.model = model
        self.effort = effort
        self.completion = completion
    }

    private enum CodingKeys: String, CodingKey { case sessionID, prompt, base, projectRoot, provider, model, effort, completion, projectID, asAgent, name }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        prompt = try container.decode(String.self, forKey: .prompt)
        base = try container.decodeIfPresent(String.self, forKey: .base)
        projectRoot = try container.decodeIfPresent(Bool.self, forKey: .projectRoot)
        provider = try container.decodeIfPresent(ProviderID.self, forKey: .provider)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        effort = try container.decodeIfPresent(String.self, forKey: .effort)
        completion = (try? container.decodeIfPresent(String.self, forKey: .completion)).flatMap { $0.isEmpty ? nil : $0 }
        projectID = try container.decodeIfPresent(ProjectID.self, forKey: .projectID)
        asAgent = try container.decodeIfPresent(Bool.self, forKey: .asAgent)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// `.spawnPending` (152, #1069): the spawn waits for the person as an implicit item of the session's pending plan.
public struct SpawnPending: Codable, Hashable, Sendable {
    public var planID: String
    public var itemID: String

    public init(planID: String, itemID: String) {
        self.planID = planID
        self.itemID = itemID
    }
}

/// The person's answer to a pending plan.
public enum SpawnApprovalAnswer: String, Codable, Hashable, Sendable {
    /// Approve the plan: its implicit items start now, its declared ones as the agent asks for them.
    case allow
    case deny
}

/// `session.plan.answer` (152, #1069): person-only -> `.accepted`. `notFound` unless the session's plan has `planID` and
/// is still pending (answered, replaced, revoked or archived meanwhile).
public struct SpawnPlanAnswerParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var planID: String
    public var answer: SpawnApprovalAnswer
    /// The items the card showed, in order: an Allow of a plan whose items differ is refused (`invalidRequest`), so it never
    /// covers a session the person wasn't shown. Nil = not checked.
    public var itemIDs: [String]?

    public init(sessionID: SessionID, planID: String, answer: SpawnApprovalAnswer, itemIDs: [String]? = nil) {
        self.sessionID = sessionID
        self.planID = planID
        self.answer = answer
        self.itemIDs = itemIDs
    }
}

/// `project.setPlanApproval` (152, #1069): person-only -> `.project`. `value` nil = use the host setting.
public struct ProjectPlanApprovalParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var value: PlanApproval?

    public init(projectID: ProjectID, value: PlanApproval?) {
        self.projectID = projectID
        self.value = value
    }
}

/// The live-children cap (`sessions.maxLiveChildren`, ADR 0032): how many attached, unfinished children one session may
/// have. THE range rule for daemon and clients.
public enum LiveChildrenCap {
    public static let defaultValue = 8
    public static let range = 1...SpawnPlan.maxItems

    public static func clamped(_ value: Int) -> Int { min(max(value, range.lowerBound), range.upperBound) }
}
