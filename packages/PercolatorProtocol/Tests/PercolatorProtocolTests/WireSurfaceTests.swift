import CryptoKit
import Foundation
import Testing
@testable import PercolatorProtocol

/// Pins the wire surface of each protocol version. Policy: any change to these lists (or the data-frame layout)
/// bumps `ProtocolVersion.current`; edit the CURRENT version's entry only together with the bump, never retroactively.
@Suite struct WireSurfaceTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "n", path: "/", isGitRepository: false)
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: project.id, name: "n", workspace: .root, status: .idle,
        agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )
    static let agent = AgentID(host: host, local: "a")
    static let terminal = TerminalID(host: host, local: "t")
    static let info = TerminalInfo(id: terminal, name: "n", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))

    /// Exhaustive on purpose: adding a case breaks this build, forcing a deliberate edit here.
    static func method(_ request: Request) -> String {
        switch request {
        case .hello: "hello"
        case .projectAdd: "project.add"
        case .hostBrowse: "host.browse"
        case .projectTrust: "project.trust"
        case .projectSetTrust: "project.setTrust"
        case .projectSetTint: "project.setTint"
        case .projectBranches: "project.branches"
        case .linkPreview: "link.preview"
        case .projectRename: "project.rename"
        case .projectRemove: "project.remove"
        case .projectsSetGrouping: "projects.setGrouping"
        case .sessionCreate: "session.create"
        case .sessionPreviewWorkspace: "session.previewWorkspace"
        case .sessionArchive: "session.archive"
        case .sessionUnarchive: "session.unarchive"
        case .sessionRename: "session.rename"
        case .layoutApply: "layout.apply"
        case .sessionMarkSeen: "session.markSeen"
        case .agentPrompt: "agent.prompt"
        case .agentInterrupt: "agent.interrupt"
        case .agentRespond: "agent.respond"
        case .agentSubscribe: "agent.subscribe"
        case .agentUnsubscribe: "agent.unsubscribe"
        case .agentHistory: "agent.history"
        case .agentOpenInTerminal: "agent.openInTerminal"
        case .agentReturnToRendered: "agent.returnToRendered"
        case .agentClear: "agent.clear"
        case .agentQueueSendNow: "agent.queueSendNow"
        case .agentQueueCancel: "agent.queueCancel"
        case .agentQueueTake: "agent.queueTake"
        case .taskOutput: "task.output"
        case .taskStop: "task.stop"
        case .terminalOpen: "terminal.open"
        case .terminalClose: "terminal.close"
        case .terminalRestart: "terminal.restart"
        case .terminalResize: "terminal.resize"
        case .terminalSubscribe: "terminal.subscribe"
        case .terminalUnsubscribe: "terminal.unsubscribe"
        case .diffSubscribe: "diff.subscribe"
        case .diffUnsubscribe: "diff.unsubscribe"
        case .diffFile: "diff.file"
        case .accountList: "account.list"
        case .accountCreate: "account.create"
        case .accountRename: "account.rename"
        case .accountRemove: "account.remove"
        case .accountRefresh: "account.refresh"
        case .accountLogin: "account.login"
        case .accountLoginSubmitCode: "account.loginSubmitCode"
        case .accountLoginCancel: "account.loginCancel"
        case .sessionSetAccount: "session.setAccount"
        case .projectSetDefaultAccount: "project.setDefaultAccount"
        case .projectSetDefault: "project.setDefault"
        case .accountSetDefault: "account.setDefault"
        case .agentSetSettings: "agent.setSettings"
        case .projectSetAgentDefaults: "project.setAgentDefaults"
        case .pairingApprove: "pairing.approve"
        case .pairingDeny: "pairing.deny"
        case .deviceList: "device.list"
        case .deviceRevoke: "device.revoke"
        case .remoteStatus: "remote.status"
        case .remoteConfigure: "remote.configure"
        case .remoteInterfaces: "remote.interfaces"
        case .invitationCreate: "invitation.create"
        case .invitationCancel: "invitation.cancel"
        case .daemonShutdown: "daemon.shutdown"
        case .hostCheckAccess: "host.checkAccess"
        case .sub: "sub"
        case .unsub: "unsub"
        }
    }

    static func kind(_ response: Response) -> String {
        switch response {
        case .welcome: "welcome"
        case .project: "project"
        case .projectRemoved: "projectRemoved"
        case .projectGrouping: "projectGrouping"
        case .defaultAccount: "defaultAccount"
        case .projectTrust: "projectTrust"
        case .session: "session"
        case .sessionCreated: "sessionCreated"
        case .agent: "agent"
        case .workspacePreview: "workspacePreview"
        case .branches: "branches"
        case .hostDirectory: "hostDirectory"
        case .linkPreview: "linkPreview"
        case .accepted: "accepted"
        case .conversation: "conversation"
        case .history: "history"
        case .taskOutput: "taskOutput"
        case .queueTaken: "queueTaken"
        case .terminal: "terminal"
        case .terminalStream: "terminalStream"
        case .diffSummary: "diffSummary"
        case .diffFile: "diffFile"
        case .accounts: "accounts"
        case .account: "account"
        case .accountLoginURL: "accountLoginURL"
        case .pairing: "pairing"
        case .devices: "devices"
        case .remoteStatus: "remoteStatus"
        case .remoteInterfaces: "remoteInterfaces"
        case .invitation: "invitation"
        case .hostAccess: "hostAccess"
        case .failure: "failure"
        }
    }

    static func name(_ event: Event) -> String {
        switch event {
        case .projectUpserted: "project.upserted"
        case .projectRemoved: "project.removed"
        case .projectsOrder: "projects.order"
        case .accountsDefault: "accounts.default"
        case .sessionUpserted: "session.upserted"
        case .accountsUpdated: "accounts"
        case .usageUpdated: "usage"
        case .modelCatalogUpdated: "modelCatalog"
        case .slashCommandsUpdated: "slashCommands"
        case .providersUpdated: "providers"
        case .accountLoginNeedsCode: "account.loginNeedsCode"
        case .accountLoginResult: "account.loginResult"
        case .pairingRequested: "pairing.requested"
        case .pairingResult: "pairing.result"
        case .devicesUpdated: "devices"
        case .remoteStatusUpdated: "remote.status"
        case .invitationResult: "invitation.result"
        case .daemonStopping: "daemon.stopping"
        case .hostAccessUpdated: "host.access"
        }
    }

    static func type(_ envelope: Envelope) -> String {
        switch envelope {
        case .request: "req"
        case .response: "res"
        case .event: "evt"
        case .stream: "stream"
        case .terminalNotice: "tnote"
        case .diff: "diff"
        }
    }

    static func agentEventType(_ event: AgentEvent) -> String {
        switch event {
        case .sessionStarted: "sessionStarted"
        case .userMessage: "userMessage"
        case .messageStarted: "messageStarted"
        case .blockStarted: "blockStarted"
        case .blockDelta: "blockDelta"
        case .assistantBlocks: "assistantBlocks"
        case .toolResult: "toolResult"
        case .permissionRequested: "permissionRequested"
        case .permissionResolved: "permissionResolved"
        case .turnCompleted: "turnCompleted"
        case .processExited: "processExited"
        case .unrecognized: "unrecognized"
        case .truncated: "truncated"
        case .streamDropped: "streamDropped"
        case .limitReached: "limitReached"
        case .taskUpdated: "taskUpdated"
        case .conversationCleared: "conversationCleared"
        case .queueChanged: "queueChanged"
        }
    }

    static func allAgentEvents() -> [AgentEvent] {
        [
            .sessionStarted(AgentSessionInfo(conversationID: "c", model: nil, cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil)),
            .userMessage(UserMessage(id: "u", text: "", parentToolUseID: nil)),
            .messageStarted(MessageStart(messageID: "m", parentToolUseID: nil)),
            .blockStarted(BlockStart(messageID: "m", index: 0, block: .text(""))),
            .blockDelta(BlockDelta(messageID: "m", index: 0, kind: .text, text: "")),
            .assistantBlocks(AssistantBlocks(messageID: "m", parentToolUseID: nil, startIndex: 0, blocks: [])),
            .toolResult(ToolResult(toolUseID: "t", content: "", isError: false, truncated: false)),
            .permissionRequested(PermissionRequest(id: "r", toolName: "Bash", toolUseID: nil, input: .null, description: nil, questions: nil)),
            .permissionResolved(PermissionResolution(requestID: "r", outcome: .allowed)),
            .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)),
            .processExited(ProcessExit(status: 0, signaled: false, message: nil)),
            .unrecognized(.null),
            .truncated(TruncatedEvent(kind: "blockDelta", size: 0)),
            .streamDropped(StreamDrop(reason: "")),
            .limitReached(AgentLimit(kind: .session)),
            .taskUpdated(AgentTask(id: "t", kind: .command, title: "", startedAt: Date(timeIntervalSince1970: 0))),
            .conversationCleared,
            .queueChanged(PromptQueue()),
        ]
    }

    /// Agent event types carried in `stream` envelopes; pinned from version 6.
    static let agentEventSurfaces: [Int: [String]] = [
        6: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
            "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        7: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
            "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        8: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
            "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        9: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
            "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        10: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        11: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        12: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        13: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        14: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        15: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        16: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        17: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        18: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        19: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        20: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        21: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        22: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped"],
        23: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached"],
        24: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated"],
        25: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated"],
        26: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated"],
        27: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated"],
        28: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated"],
        29: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated"],
        30: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared"],
        31: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared"],
        32: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared"],
        33: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        34: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        35: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        36: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        37: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        38: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        39: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        40: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        41: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        42: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        43: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        44: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        45: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
    ]

    @Test func currentVersionMatchesItsPinnedAgentEvents() throws {
        #expect(Self.agentEventSurfaces[ProtocolVersion.current] == Self.allAgentEvents().map(Self.agentEventType))
        for event in Self.allAgentEvents() {
            #expect(event.kind == Self.agentEventType(event))
            let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(event)) as? [String: Any]
            #expect(json?["type"] as? String == Self.agentEventType(event))
        }
    }

    static func allRequests() -> [Request] {
        let target = AgentTarget(agentID: agent)
        let terminalTarget = TerminalTarget(terminalID: terminal)
        return [
            .hello(Hello(protocolVersion: 0, clientKind: .test)),
            .projectAdd(ProjectAddParams(path: "/")),
            .hostBrowse(HostBrowseParams(path: "/")),
            .projectTrust(ProjectTarget(projectID: project.id)),
            .projectSetTrust(SetTrustParams(projectID: project.id, hash: nil)),
            .projectSetTint(SetTintParams(projectID: project.id, tint: nil)),
            .projectBranches(ProjectBranchesParams(projectID: project.id)),
            .linkPreview(LinkPreviewParams(url: "https://example.com")),
            .projectRename(ProjectRenameParams(projectID: project.id, name: "n")),
            .projectRemove(ProjectRemoveParams(projectID: project.id, removeWorktrees: false, force: false)),
            .projectsSetGrouping(ProjectGrouping(groupByParent: true)),
            .sessionCreate(SessionCreateParams(projectID: project.id, name: "n", workspace: nil)),
            .sessionPreviewWorkspace(SessionPreviewParams(projectID: project.id, name: "n", workspace: nil)),
            .sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false)),
            .sessionUnarchive(SessionTarget(sessionID: session.id)),
            .sessionRename(SessionRenameParams(sessionID: session.id, name: "n", branch: "b")),
            .layoutApply(LayoutApplyParams(sessionID: session.id, op: .closeTab(.diff))),
            .sessionMarkSeen(SessionTarget(sessionID: session.id)),
            .agentPrompt(AgentPromptParams(agentID: agent, text: "")),
            .agentInterrupt(target),
            .agentRespond(AgentRespondParams(agentID: agent, requestID: "r", decision: .allow)),
            .agentSubscribe(target),
            .agentUnsubscribe(target),
            .agentHistory(AgentHistoryParams(agentID: agent, before: 0, limit: nil)),
            .agentOpenInTerminal(OpenInTerminalParams(agentID: agent, interrupt: false, cols: 80, rows: 24)),
            .agentReturnToRendered(target),
            .agentClear(target),
            .agentQueueSendNow(QueuedPromptTarget(agentID: agent, id: "q")),
            .agentQueueCancel(QueuedPromptTarget(agentID: agent, id: "q")),
            .agentQueueTake(QueuedPromptTarget(agentID: agent, id: "q")),
            .taskOutput(TaskOutputParams(agentID: agent, taskID: "t", offset: nil)),
            .taskStop(TaskStopParams(agentID: agent, taskID: "t")),
            .terminalOpen(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24)),
            .terminalClose(terminalTarget),
            .terminalRestart(TerminalRestartParams(terminalID: terminal, cols: 80, rows: 24)),
            .terminalResize(TerminalResizeParams(terminalID: terminal, cols: 80, rows: 24)),
            .terminalSubscribe(TerminalSubscribeParams(terminalID: terminal, streamID: 1)),
            .terminalUnsubscribe(terminalTarget),
            .diffSubscribe(SessionTarget(sessionID: session.id)),
            .diffUnsubscribe(SessionTarget(sessionID: session.id)),
            .diffFile(DiffFileParams(sessionID: session.id, path: "a")),
            .accountList,
            .accountCreate(AccountCreateParams(label: "l")),
            .accountRename(AccountRenameParams(accountID: "a", label: "l")),
            .accountRemove(AccountRemoveParams(accountID: "a", force: false)),
            .accountRefresh(AccountTarget(accountID: "a")),
            .accountLogin(AccountLoginParams(accountID: "a", isNewAccount: false)),
            .accountLoginSubmitCode(AccountLoginCodeParams(accountID: "a", code: "c")),
            .accountLoginCancel(AccountTarget(accountID: "a")),
            .sessionSetAccount(SetAccountParams(sessionID: session.id, accountID: nil)),
            .projectSetDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: nil)),
            .projectSetDefault(SetProjectDefaultParams(projectID: project.id)),
            .accountSetDefault(SetDefaultAccountParams(accountID: nil)),
            .agentSetSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings())),
            .projectSetAgentDefaults(SetProjectAgentDefaultsParams(projectID: project.id, settings: AgentSettings())),
            .pairingApprove(id: "p"),
            .pairingDeny(id: "p"),
            .deviceList,
            .deviceRevoke(id: "d-00000000"),
            .remoteStatus,
            .remoteConfigure(RemoteConfigureParams(enabled: true)), .remoteInterfaces,
            .invitationCreate, .invitationCancel(id: "i"),
            .daemonShutdown(DaemonShutdownParams(restart: true)),
            .hostCheckAccess,
            .sub(.session(session.id)),
            .unsub(.session(session.id)),
        ]
    }

    static func allResponses() -> [Response] {
        [
            .welcome(Welcome(protocolVersion: 0, daemonVersion: "", hostID: host, snapshot: Snapshot(projects: [], sessions: []), seq: 0)),
            .project(project),
            .projectRemoved(ProjectRemoval(projectID: project.id, keptWorktrees: [])),
            .projectGrouping(ProjectGrouping(groupByParent: true)),
            .defaultAccount(DefaultAccount(accountID: nil)),
            .projectTrust(ProjectTrustStatus(projectID: project.id, state: .noCommands, hash: nil, items: [])),
            .session(session),
            .sessionCreated(SessionCreated(session: session, promptError: nil)),
            .agent(Agent(id: agent, conversationID: nil, previousConversationIDs: [])),
            .workspacePreview(WorkspacePreview(kind: .worktree, branch: "b", directoryName: "d")),
            .branches(ProjectBranches(branches: [BranchInfo(name: "main")], defaultBase: "HEAD")),
            .hostDirectory(HostDirectory(path: "/", home: "/", parent: nil, entries: [], places: [], projectFolders: [])),
            .linkPreview(LinkPreview(url: "https://example.com", kind: .generic, title: "t", fetchedAt: Date(timeIntervalSince1970: 0))),
            .accepted,
            .conversation(ConversationSnapshot(agentID: agent, conversation: Conversation(), seq: 0)),
            .history(AgentHistoryPage(agentID: agent, firstIndex: 0, items: [], toolResults: [:], hasMore: false)),
            .taskOutput(TaskOutput(text: "", nextOffset: 0, running: false, truncated: false)),
            .queueTaken(QueueTaken(text: "")),
            .terminal(info),
            .terminalStream(TerminalSubscription(terminalID: terminal, streamID: 1, replayStart: 0, replayEnd: 0, cols: 80, rows: 24, info: info)),
            .diffSummary(DiffSummary(sessionID: session.id, revision: 0, base: nil, files: [], truncated: false)),
            .diffFile(DiffFile(sessionID: session.id, path: "a", hash: "h", isBinary: false, tooLarge: false, hunks: [])),
            .accounts([]),
            .account(Account(id: "default", label: "Default", createdAt: Date(timeIntervalSince1970: 0))),
            .accountLoginURL("https://claude.ai/oauth/authorize"),
            .pairing(PairingInfo(id: "p", code: "123456", deviceName: nil, expiresAt: Date(timeIntervalSince1970: 0))),
            .devices([]),
            .remoteStatus(RemoteStatus(enabled: false, listening: [], failure: nil, connections: 0)),
            .remoteInterfaces([RemoteInterface(name: "en0", address: "192.168.1.5", label: "Wi-Fi", kind: .wifi)]),
            .invitation(Invitation(id: "i", link: "percolator://pair", urls: [], hostKey: "k", expiresAt: Date(timeIntervalSince1970: 0))),
            .hostAccess(HostAccess(fullDiskAccess: false)),
            .failure(ProtocolError(code: .internalError, message: "")),
        ]
    }

    static func allEvents() -> [Event] {
        [
            .projectUpserted(project), .projectRemoved(ProjectRemoved(projectID: project.id)), .projectsOrder(ProjectOrder(grouping: .default, ids: [project.id])), .accountsDefault(DefaultAccount(accountID: nil)),
            .sessionUpserted(session), .accountsUpdated([]),
            .usageUpdated([:]), .modelCatalogUpdated(provider: .claude, models: []), .slashCommandsUpdated(provider: .claude, names: []),
            .providersUpdated([]),
            .accountLoginNeedsCode(AccountTarget(accountID: "a")), .accountLoginResult(AccountLoginResult(accountID: "a", ok: true)),
            .pairingRequested(PairingInfo(id: "p", code: "123456", deviceName: "iPhone", expiresAt: Date(timeIntervalSince1970: 0))),
            .pairingResult(PairingResult(id: "p", outcome: .approved)), .devicesUpdated([]),
            .invitationResult(InvitationResult(id: "i", outcome: .paired)), .remoteStatusUpdated(RemoteStatus(enabled: false, listening: [], connections: 0)),
            .hostAccessUpdated(HostAccess(fullDiskAccess: true)), .daemonStopping(DaemonStopping(restart: false)),
        ]
    }

    static func allEnvelopes() -> [Envelope] {
        [
            .request(id: 1, .projectAdd(ProjectAddParams(path: "/"))),
            .response(id: 1, .accepted),
            .event(SequencedEvent(seq: 1, event: .projectUpserted(project))),
            .stream(AgentStreamEvent(agentID: agent, seq: 1, event: .toolResult(ToolResult(toolUseID: "t", content: "", isError: false, truncated: false)))),
            .terminalNotice(TerminalNotice(terminalID: terminal, streamID: 1, kind: .exited)),
            .diff(DiffSummary(sessionID: session.id, revision: 0, base: nil, files: [], truncated: false)),
        ]
    }

    static let responseSurfaces: [Int: [String]] = [
        1: ["welcome", "project", "session", "accepted", "failure"],
        2: ["welcome", "project", "session", "accepted", "conversation", "terminal", "terminalStream", "failure"],
        3: ["welcome", "project", "session", "accepted", "conversation", "terminal", "terminalStream", "failure"],
        4: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "terminal", "terminalStream", "failure"],
        5: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "terminal", "terminalStream", "failure"],
        6: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "failure"],
        7: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "failure"],
        8: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "failure"],
        9: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "failure"],
        10: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "failure"],
        11: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "failure"],
        12: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "failure"],
        13: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "failure"],
        14: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "failure"],
        15: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "failure"],
        16: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "failure"],
        17: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "invitation", "failure"],
        18: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        19: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        20: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        21: ["welcome", "project", "projectTrust", "session", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        22: ["welcome", "project", "projectTrust", "session", "workspacePreview", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        23: ["welcome", "project", "projectTrust", "session", "workspacePreview", "accepted", "conversation", "history", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        24: ["welcome", "project", "projectTrust", "session", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        25: ["welcome", "project", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        26: ["welcome", "project", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        27: ["welcome", "project", "projectGrouping", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        28: ["welcome", "project", "projectGrouping", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        29: ["welcome", "project", "projectGrouping", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        30: ["welcome", "project", "projectGrouping", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        31: ["welcome", "project", "projectGrouping", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        32: ["welcome", "project", "projectGrouping", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        33: ["welcome", "project", "projectGrouping", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        34: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        35: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        36: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "agent", "workspacePreview", "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account", "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        37: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        38: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        39: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        40: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        41: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        42: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "hostDirectory",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        43: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "hostDirectory", "linkPreview",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "failure"],
        44: ["welcome", "project", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "hostDirectory", "linkPreview",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "failure"],
        45: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "hostDirectory", "linkPreview",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "failure"],
    ]
    static let eventSurfaces: [Int: [String]] = [
        1: ["project.upserted", "session.upserted"],
        2: ["project.upserted", "session.upserted"],
        3: ["project.upserted", "session.upserted"],
        4: ["project.upserted", "session.upserted"],
        5: ["project.upserted", "session.upserted"],
        6: ["project.upserted", "session.upserted"],
        7: ["project.upserted", "session.upserted"],
        8: ["project.upserted", "session.upserted", "accounts"],
        9: ["project.upserted", "session.upserted", "accounts"],
        10: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult"],
        11: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult"],
        12: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult"],
        13: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices"],
        14: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices"],
        15: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices"],
        16: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices"],
        17: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        18: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        19: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        20: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        21: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        22: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        23: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        24: ["project.upserted", "session.upserted", "accounts", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        25: ["project.upserted", "session.upserted", "accounts", "usage", "modelCatalog", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        26: ["project.upserted", "session.upserted", "accounts", "usage", "modelCatalog", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        27: ["project.upserted", "projects.order", "session.upserted", "accounts", "usage", "modelCatalog", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        28: ["project.upserted", "projects.order", "session.upserted", "accounts", "usage", "modelCatalog", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result"],
        29: ["project.upserted", "projects.order", "session.upserted", "accounts", "usage", "modelCatalog", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status"],
        30: ["project.upserted", "projects.order", "session.upserted", "accounts", "usage", "modelCatalog", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status"],
        31: ["project.upserted", "projects.order", "session.upserted", "accounts", "usage", "modelCatalog", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status"],
        32: ["project.upserted", "projects.order", "session.upserted", "accounts", "usage", "modelCatalog", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status"],
        33: ["project.upserted", "projects.order", "session.upserted", "accounts", "usage", "modelCatalog", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status"],
        34: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status"],
        35: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status"],
        36: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "daemon.stopping"],
        37: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "daemon.stopping"],
        38: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "daemon.stopping"],
        39: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "daemon.stopping"],
        40: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "daemon.stopping"],
        41: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "daemon.stopping"],
        42: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "daemon.stopping"],
        43: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "daemon.stopping"],
        44: ["project.upserted", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        45: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
    ]
    static let envelopeSurfaces: [Int: [String]] = [
        1: ["req", "res", "evt"],
        2: ["req", "res", "evt", "stream", "tnote"],
        3: ["req", "res", "evt", "stream", "tnote"],
        4: ["req", "res", "evt", "stream", "tnote"],
        5: ["req", "res", "evt", "stream", "tnote"],
        6: ["req", "res", "evt", "stream", "tnote"],
        7: ["req", "res", "evt", "stream", "tnote", "diff"],
        8: ["req", "res", "evt", "stream", "tnote", "diff"],
        9: ["req", "res", "evt", "stream", "tnote", "diff"],
        10: ["req", "res", "evt", "stream", "tnote", "diff"],
        11: ["req", "res", "evt", "stream", "tnote", "diff"],
        12: ["req", "res", "evt", "stream", "tnote", "diff"],
        13: ["req", "res", "evt", "stream", "tnote", "diff"],
        14: ["req", "res", "evt", "stream", "tnote", "diff"],
        15: ["req", "res", "evt", "stream", "tnote", "diff"],
        16: ["req", "res", "evt", "stream", "tnote", "diff"],
        17: ["req", "res", "evt", "stream", "tnote", "diff"],
        18: ["req", "res", "evt", "stream", "tnote", "diff"],
        19: ["req", "res", "evt", "stream", "tnote", "diff"],
        20: ["req", "res", "evt", "stream", "tnote", "diff"],
        21: ["req", "res", "evt", "stream", "tnote", "diff"],
        22: ["req", "res", "evt", "stream", "tnote", "diff"],
        23: ["req", "res", "evt", "stream", "tnote", "diff"],
        24: ["req", "res", "evt", "stream", "tnote", "diff"],
        25: ["req", "res", "evt", "stream", "tnote", "diff"],
        26: ["req", "res", "evt", "stream", "tnote", "diff"],
        27: ["req", "res", "evt", "stream", "tnote", "diff"],
        28: ["req", "res", "evt", "stream", "tnote", "diff"],
        29: ["req", "res", "evt", "stream", "tnote", "diff"],
        30: ["req", "res", "evt", "stream", "tnote", "diff"],
        31: ["req", "res", "evt", "stream", "tnote", "diff"],
        32: ["req", "res", "evt", "stream", "tnote", "diff"],
        33: ["req", "res", "evt", "stream", "tnote", "diff"],
        34: ["req", "res", "evt", "stream", "tnote", "diff"],
        35: ["req", "res", "evt", "stream", "tnote", "diff"],
        36: ["req", "res", "evt", "stream", "tnote", "diff"],
        37: ["req", "res", "evt", "stream", "tnote", "diff"],
        38: ["req", "res", "evt", "stream", "tnote", "diff"],
        39: ["req", "res", "evt", "stream", "tnote", "diff"],
        40: ["req", "res", "evt", "stream", "tnote", "diff"],
        41: ["req", "res", "evt", "stream", "tnote", "diff"],
        42: ["req", "res", "evt", "stream", "tnote", "diff"],
        43: ["req", "res", "evt", "stream", "tnote", "diff"],
        44: ["req", "res", "evt", "stream", "tnote", "diff"],
        45: ["req", "res", "evt", "stream", "tnote", "diff"],
    ]
    /// Data-frame header: u32 BE stream ID + u64 BE offset (introduced with version 2).
    static let dataHeaderLengths: [Int: Int] = [2: 12, 3: 12, 4: 12, 5: 12, 6: 12, 7: 12, 8: 12, 9: 12, 10: 12, 11: 12, 12: 12, 13: 12, 14: 12, 15: 12, 16: 12, 17: 12, 18: 12, 19: 12, 20: 12, 21: 12, 22: 12, 23: 12, 24: 12, 25: 12, 26: 12, 27: 12, 28: 12, 29: 12, 30: 12, 31: 12, 32: 12, 33: 12, 34: 12, 35: 12, 36: 12, 37: 12, 38: 12, 39: 12, 40: 12, 41: 12, 42: 12, 43: 12, 44: 12, 45: 12]
    /// Golden header bytes for `TerminalData(streamID: 1, offset: 0x0102030405060708, ...)`: field order and endianness.
    /// `TerminalTests.dataFrameHeaderIsPinned` asserts the same bytes from the codec's side.
    static let dataHeaderGolden: [Int: [UInt8]] = [
        2: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        3: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        4: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        5: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        6: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        7: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        8: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        9: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        10: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        11: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        12: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        13: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        14: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        15: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        16: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        17: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        18: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        19: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        20: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        21: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        22: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        23: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        24: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        25: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        26: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        27: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        28: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        29: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        30: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        31: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        32: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        33: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        34: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        35: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        36: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        37: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        38: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        39: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        40: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        41: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        42: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        43: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        44: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        45: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
    ]

    /// `ProtocolError.Code` raw values, in declaration order; pinned from version 9.
    static let errorCodeSurfaces: [Int: [String]] = [
        9: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
            "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
            "accountExists", "accountInUse"],
        10: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse"],
        11: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse"],
        12: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse"],
        13: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired"],
        14: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired"],
        15: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired"],
        16: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired"],
        17: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        18: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        19: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        20: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        21: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        22: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        23: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        24: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        25: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        26: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        27: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable"],
        28: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName"],
        29: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName"],
        30: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName"],
        31: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName"],
        32: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName"],
        33: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName"],
        34: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName"],
        35: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName"],
        36: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName"],
        37: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName", "branchExists", "branchCheckedOut"],
        38: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName", "branchExists", "branchCheckedOut"],
        39: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName", "branchExists", "branchCheckedOut",
             "providerUnavailable", "worktreeMissing"],
        40: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName", "branchExists", "branchCheckedOut",
             "providerUnavailable", "worktreeMissing"],
        41: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName", "branchExists", "branchCheckedOut",
             "providerUnavailable", "worktreeMissing"],
        42: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName", "branchExists", "branchCheckedOut",
             "providerUnavailable", "worktreeMissing", "permissionDenied"],
        43: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName", "branchExists", "branchCheckedOut",
             "providerUnavailable", "worktreeMissing", "permissionDenied", "previewUnavailable"],
        44: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName", "branchExists", "branchCheckedOut",
             "providerUnavailable", "worktreeMissing", "permissionDenied", "previewUnavailable"],
        45: ["invalidRequest", "notFound", "gitFailed", "workspaceDirty", "versionMismatch", "internalError", "sessionBusy",
             "launchFailed", "notAGitRepo", "turnActive", "inTerminal", "invalidTint", "accountLocked", "accountUnavailable",
             "accountExists", "accountInUse",
             "pairingBusy", "notPaired", "invitationInvalid", "invitationExpired", "invitationUsed", "remoteUnavailable", "invalidBranchName", "branchExists", "branchCheckedOut",
             "providerUnavailable", "worktreeMissing", "permissionDenied", "previewUnavailable"],
    ]

    /// Remote Noise handshake message lengths (XX: `-> e`, `<- e, ee, s, es`, `-> s, se`); pinned from version 13.
    /// 15: the initiator nonce commitment, `SHA256(n)` in message 1 and `n` in message 3 (#162).
    static let handshakeMessageLengths: [Int: [Int]] = [
        13: [32, 96, 64],
        14: [32, 96, 64],
        15: [64, 96, 96],
        16: [64, 96, 96],
        17: [64, 96, 96],
        18: [64, 96, 96],
        19: [64, 96, 96],
        20: [64, 96, 96],
        21: [64, 96, 96],
        22: [64, 96, 96],
        23: [64, 96, 96],
        24: [64, 96, 96],
        25: [64, 96, 96],
        26: [64, 96, 96],
        27: [64, 96, 96],
        28: [64, 96, 96],
        29: [64, 96, 96],
        30: [64, 96, 96],
        31: [64, 96, 96],
        32: [64, 96, 96],
        33: [64, 96, 96],
        34: [64, 96, 96],
        35: [64, 96, 96],
        36: [64, 96, 96],
        37: [64, 96, 96],
        38: [64, 96, 96],
        39: [64, 96, 96],
        40: [64, 96, 96],
        41: [64, 96, 96],
        42: [64, 96, 96],
        43: [64, 96, 96],
        44: [64, 96, 96],
        45: [64, 96, 96],
    ]

    /// The invited (`Noise_XXpsk0`) handshake's message lengths (`-> id, e, enc(commitment)`, then as XX); pinned from
    /// version 20 (#176).
    static let invitedHandshakeMessageLengths: [Int: [Int]] = [
        20: [96, 96, 96],
        21: [96, 96, 96],
        22: [96, 96, 96],
        23: [96, 96, 96],
        24: [96, 96, 96],
        25: [96, 96, 96],
        26: [96, 96, 96],
        27: [96, 96, 96],
        28: [96, 96, 96],
        29: [96, 96, 96],
        30: [96, 96, 96],
        31: [96, 96, 96],
        32: [96, 96, 96],
        33: [96, 96, 96],
        34: [96, 96, 96],
        35: [96, 96, 96],
        36: [96, 96, 96],
        37: [96, 96, 96],
        38: [96, 96, 96],
        39: [96, 96, 96],
        40: [96, 96, 96],
        41: [96, 96, 96],
        42: [96, 96, 96],
        43: [96, 96, 96],
        44: [96, 96, 96],
        45: [96, 96, 96],
    ]

    /// The cleartext refusal byte a responder sends in place of an invited message 2; pinned from version 20 (#176).
    static let invitationRefusalBytes: [Int: [String: UInt8]] = [
        20: ["expired": 1, "used": 2, "invalid": 3],
        21: ["expired": 1, "used": 2, "invalid": 3],
        22: ["expired": 1, "used": 2, "invalid": 3],
        23: ["expired": 1, "used": 2, "invalid": 3],
        24: ["expired": 1, "used": 2, "invalid": 3],
        25: ["expired": 1, "used": 2, "invalid": 3],
        26: ["expired": 1, "used": 2, "invalid": 3],
        27: ["expired": 1, "used": 2, "invalid": 3],
        28: ["expired": 1, "used": 2, "invalid": 3],
        29: ["expired": 1, "used": 2, "invalid": 3],
        30: ["expired": 1, "used": 2, "invalid": 3],
        31: ["expired": 1, "used": 2, "invalid": 3],
        32: ["expired": 1, "used": 2, "invalid": 3],
        33: ["expired": 1, "used": 2, "invalid": 3],
        34: ["expired": 1, "used": 2, "invalid": 3],
        35: ["expired": 1, "used": 2, "invalid": 3],
        36: ["expired": 1, "used": 2, "invalid": 3],
        37: ["expired": 1, "used": 2, "invalid": 3],
        38: ["expired": 1, "used": 2, "invalid": 3],
        39: ["expired": 1, "used": 2, "invalid": 3],
        40: ["expired": 1, "used": 2, "invalid": 3],
        41: ["expired": 1, "used": 2, "invalid": 3],
        42: ["expired": 1, "used": 2, "invalid": 3],
        43: ["expired": 1, "used": 2, "invalid": 3],
        44: ["expired": 1, "used": 2, "invalid": 3],
        45: ["expired": 1, "used": 2, "invalid": 3],
    ]

    @Test func currentVersionMatchesItsPinnedInvitedHandshake() async throws {
        let token = Data((0..<16).map { UInt8($0) })
        let (clientBase, serverBase) = MemoryTransport.pair()
        let client = SecureTransport(base: clientBase, role: .initiator, staticKey: .init(), invitation: InvitedHandshake.Token(token))
        let server = SecureTransport(
            base: serverBase, role: .responder, staticKey: .init(), invitationLookup: { _ in .psk(InvitationProofs.psk(token: token)) }
        )
        defer { client.cancel(); server.cancel() }
        async let serverStarted: Void = server.start()
        try await client.start()
        try await serverStarted
        #expect(client.invitationID != nil, "the invited handshake ran")
        let lengths = [clientBase.sent[0], serverBase.sent[0], clientBase.sent[1]].map(\.payload.count)
        #expect(Self.invitedHandshakeMessageLengths[ProtocolVersion.current] == lengths)
    }

    /// The message structs' JSON keys with every field set; pinned from 32, which added `sentAt` (#146); 33 adds the queue (#148).
    static let messageFieldSurfaces: [Int: [String: [String]]] = [
        32: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
        ],
        33: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        34: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        35: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        36: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        37: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        38: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        39: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        40: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        41: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        42: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        43: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
        ],
        44: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
            "HostAccess": ["fullDiskAccess"],
        ],
        45: [
            "UserMessage": ["id", "parentToolUseID", "sentAt", "text"],
            "AssistantMessage": ["blocks", "id", "parentToolUseID", "sentAt"],
            "AssistantBlocks": ["blocks", "messageID", "parentToolUseID", "sentAt", "startIndex"],
            "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolResults"],
            "PromptQueue": ["items", "paused"],
            "QueuedPrompt": ["id", "queuedAt", "text"],
            "QueuedPromptTarget": ["agentID", "id"],
            "HostAccess": ["fullDiskAccess"],
        ],
    ]

    @Test func currentVersionMatchesItsPinnedMessageFields() throws {
        let date = Date(timeIntervalSince1970: 0)
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let current = try [
            "UserMessage": keys(UserMessage(id: "u", text: "", parentToolUseID: "p", sentAt: date)),
            "AssistantMessage": keys(AssistantMessage(id: "m", parentToolUseID: "p", blocks: [], sentAt: date)),
            "AssistantBlocks": keys(AssistantBlocks(messageID: "m", parentToolUseID: "p", startIndex: 0, blocks: [], sentAt: date)),
            "Conversation": keys(Conversation(queue: PromptQueue(items: [QueuedPrompt(id: "q", text: "t", queuedAt: date)]))),
            "PromptQueue": keys(PromptQueue(items: [], paused: true)),
            "QueuedPrompt": keys(QueuedPrompt(id: "q", text: "t", queuedAt: date)),
            "QueuedPromptTarget": keys(QueuedPromptTarget(agentID: Self.agent, id: "q")),
            "HostAccess": keys(HostAccess(fullDiskAccess: true)),
        ]
        #expect(Self.messageFieldSurfaces[ProtocolVersion.current] == current)
    }

    @Test func currentVersionMatchesItsPinnedRefusalBytes() {
        let current = Dictionary(uniqueKeysWithValues: InvitationRefusal.allCases.map { ("\($0)", $0.rawValue) })
        #expect(Self.invitationRefusalBytes[ProtocolVersion.current] == current)
    }

    @Test func currentVersionMatchesItsPinnedHandshake() async throws {
        let (clientBase, serverBase) = MemoryTransport.pair()
        let client = SecureTransport(base: clientBase, role: .initiator, staticKey: .init())
        let server = SecureTransport(base: serverBase, role: .responder, staticKey: .init())
        defer { client.cancel(); server.cancel() }
        async let serverStarted: Void = server.start()
        try await client.start()
        try await serverStarted
        let lengths = [clientBase.sent[0], serverBase.sent[0], clientBase.sent[1]].map(\.payload.count)
        #expect(Self.handshakeMessageLengths[ProtocolVersion.current] == lengths)
    }

    @Test func currentVersionMatchesItsPinnedErrorCodes() {
        #expect(Self.errorCodeSurfaces[ProtocolVersion.current] == ProtocolError.Code.allCases.map(\.rawValue))
    }

    @Test func currentVersionMatchesItsPinnedRequests() {
        #expect(Self.requestSurfaces[ProtocolVersion.current] == Self.allRequests().map(Self.method))
    }

    @Test func requestMethodsMatchTheirExhaustivePin() {
        for request in Self.allRequests() { #expect(request.method == Self.method(request)) }
    }

    @Test func currentVersionMatchesItsPinnedResponseKinds() {
        #expect(Self.responseSurfaces[ProtocolVersion.current] == Self.allResponses().map(Self.kind))
    }

    @Test func currentVersionMatchesItsPinnedEvents() {
        #expect(Self.eventSurfaces[ProtocolVersion.current] == Self.allEvents().map(Self.name))
        for event in Self.allEvents() { #expect(event.name == Self.name(event)) }
    }

    @Test func currentVersionMatchesItsPinnedEnvelopeTypes() throws {
        #expect(Self.envelopeSurfaces[ProtocolVersion.current] == Self.allEnvelopes().map(Self.type))
        for envelope in Self.allEnvelopes() {
            let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(envelope)) as? [String: Any]
            #expect(json?["type"] as? String == Self.type(envelope))
        }
    }

    @Test func currentVersionMatchesItsPinnedDataHeader() {
        #expect(Self.dataHeaderLengths[ProtocolVersion.current] == TerminalData.headerLength)
    }

    @Test func currentVersionMatchesItsPinnedDataHeaderBytes() {
        let frame = TerminalData(streamID: 1, offset: 0x0102_0304_0506_0708, bytes: Data([0xAA])).frame()
        #expect(Self.dataHeaderGolden[ProtocolVersion.current] == Array(frame.payload.prefix(TerminalData.headerLength)))
        #expect(Self.dataHeaderGolden[ProtocolVersion.current]?.count == Self.dataHeaderLengths[ProtocolVersion.current])
    }

    static func surfaceKind(_ surface: Surface) -> String {
        switch surface {
        case .agent: "agent"
        case .diff: "diff"
        case .terminal: "terminal"
        case .tasks: "tasks"
        case .settings: "settings"
        case .home: "home"
        case .unknown(let kind, _, _): kind
        }
    }

    static func allSurfaces() -> [Surface] { [.agent(agent), .diff, .terminal(terminal), .tasks(agent), .settings, .home] }

    /// Layout surface kinds; pinned from version 24 (a kind a peer doesn't know is kept as `.unknown`).
    static let surfaceKinds: [Int: [String]] = Dictionary(
        uniqueKeysWithValues: (24...37).map { ($0, ["agent", "diff", "terminal", "tasks"]) }
    ).merging([38: ["agent", "diff", "terminal", "tasks", "settings"], 39: ["agent", "diff", "terminal", "tasks", "settings", "home"], 40: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        41: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        42: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        43: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        44: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        45: ["agent", "diff", "terminal", "tasks", "settings", "home"],
    ]) { $1 }

    @Test func currentVersionMatchesItsPinnedSurfaceKinds() throws {
        #expect(Self.surfaceKinds[ProtocolVersion.current] == Self.allSurfaces().map(Self.surfaceKind))
        for surface in Self.allSurfaces() {
            let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(surface)) as? [String: Any]
            #expect(json?["kind"] as? String == Self.surfaceKind(surface))
        }
    }

    @Test func everyPinnedVersionIsAtMostCurrent() {
        let pinned: [Set<Int>] = [
            Set(Self.requestSurfaces.keys), Set(Self.responseSurfaces.keys), Set(Self.eventSurfaces.keys),
            Set(Self.envelopeSurfaces.keys), Set(Self.dataHeaderLengths.keys), Set(Self.dataHeaderGolden.keys),
            Set(Self.agentEventSurfaces.keys), Set(Self.errorCodeSurfaces.keys), Set(Self.handshakeMessageLengths.keys),
            Set(Self.invitedHandshakeMessageLengths.keys), Set(Self.invitationRefusalBytes.keys), Set(Self.surfaceKinds.keys),
            Set(Self.accountUsageFieldSurfaces.keys), Set(Self.messageFieldSurfaces.keys), Set(Self.providerFieldSurfaces.keys),
        ]
        for versions in pinned {
            for version in versions { #expect(version <= ProtocolVersion.current) }
        }
        // The current version is pinned in every table.
        for versions in pinned { #expect(versions.contains(ProtocolVersion.current)) }
    }

    @Test func requestResponseEventAndEnvelopeSurfacesCoverTheSameVersions() {
        #expect(Set(Self.requestSurfaces.keys) == Set(Self.responseSurfaces.keys))
        #expect(Set(Self.requestSurfaces.keys) == Set(Self.eventSurfaces.keys))
        #expect(Set(Self.requestSurfaces.keys) == Set(Self.envelopeSurfaces.keys))
    }
}

extension WireSurfaceTests {
    static let requestSurfaces: [Int: [String]] = [
        1: ["hello", "project.add", "session.create", "session.archive"],
        2: ["hello", "project.add", "session.create", "session.archive", "agent.prompt", "agent.interrupt", "agent.respond",
            "agent.subscribe", "agent.unsubscribe", "terminal.open", "terminal.close", "terminal.resize",
            "terminal.subscribe", "terminal.unsubscribe"],
        3: ["hello", "project.add", "session.create", "session.archive", "agent.prompt", "agent.interrupt", "agent.respond",
            "agent.subscribe", "agent.unsubscribe", "terminal.open", "terminal.close", "terminal.restart", "terminal.resize",
            "terminal.subscribe", "terminal.unsubscribe"],
        4: ["hello", "project.add", "project.trust", "project.setTrust", "session.create", "session.archive", "agent.prompt",
            "agent.interrupt", "agent.respond", "agent.subscribe", "agent.unsubscribe", "terminal.open", "terminal.close",
            "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe"],
        5: ["hello", "project.add", "project.trust", "project.setTrust", "session.create", "session.archive", "layout.apply",
            "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe", "agent.unsubscribe", "terminal.open",
            "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe"],
        6: ["hello", "project.add", "project.trust", "project.setTrust", "session.create", "session.archive", "layout.apply",
            "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe", "agent.unsubscribe", "agent.history",
            "terminal.open", "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe"],
        7: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
            "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
            "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
            "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
            "diff.subscribe", "diff.unsubscribe", "diff.file"],
        8: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
            "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
            "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
            "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
            "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
            "account.remove", "account.refresh", "account.loginTerminal", "session.setAccount", "project.setDefaultAccount"],
        9: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
            "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
            "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
            "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
            "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
            "account.remove", "account.refresh", "account.loginTerminal", "session.setAccount", "project.setDefaultAccount"],
        10: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount"],
        11: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount"],
        12: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount"],
        13: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "sub", "unsub"],
        14: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "sub", "unsub"],
        15: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "sub", "unsub"],
        16: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "sub", "unsub"],
        17: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        18: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        19: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        20: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        21: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        22: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        23: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        24: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        25: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        26: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        27: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        28: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        29: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        30: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        31: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        32: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        33: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        34: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        35: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "sub", "unsub"],
        36: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "daemon.shutdown", "sub", "unsub"],
        37: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "project.branches", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive", "session.rename",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "daemon.shutdown", "sub", "unsub"],
        38: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "project.branches", "project.rename", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive", "session.rename",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "daemon.shutdown", "sub", "unsub"],
        39: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "project.branches", "project.rename", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive", "session.unarchive", "session.rename",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "project.setDefault", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "daemon.shutdown", "sub", "unsub"],
        40: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "project.branches", "project.rename", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive", "session.unarchive", "session.rename",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "project.setDefault", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "daemon.shutdown", "sub", "unsub"],
        41: ["hello", "project.add", "project.trust", "project.setTrust", "project.setTint", "project.branches", "project.rename", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive", "session.unarchive", "session.rename",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "project.setDefault", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "daemon.shutdown", "sub", "unsub"],
        42: ["hello", "project.add", "host.browse", "project.trust", "project.setTrust", "project.setTint", "project.branches", "project.rename", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive", "session.unarchive", "session.rename",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "project.setDefault", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "daemon.shutdown", "sub", "unsub"],
        43: ["hello", "project.add", "host.browse", "project.trust", "project.setTrust", "project.setTint", "project.branches", "link.preview", "project.rename", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive", "session.unarchive", "session.rename",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "project.setDefault", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "daemon.shutdown", "sub", "unsub"],
        44: ["hello", "project.add", "host.browse", "project.trust", "project.setTrust", "project.setTint", "project.branches", "link.preview", "project.rename", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive", "session.unarchive", "session.rename",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "project.setDefault", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "daemon.shutdown", "host.checkAccess", "sub", "unsub"],
        45: ["hello", "project.add", "host.browse", "project.trust", "project.setTrust", "project.setTint", "project.branches", "link.preview", "project.rename", "project.remove", "projects.setGrouping", "session.create", "session.previewWorkspace",
             "session.archive", "session.unarchive", "session.rename",
             "layout.apply", "session.markSeen", "agent.prompt", "agent.interrupt", "agent.respond", "agent.subscribe",
             "agent.unsubscribe", "agent.history", "agent.openInTerminal", "agent.returnToRendered", "agent.clear", "agent.queueSendNow", "agent.queueCancel", "agent.queueTake", "task.output", "task.stop", "terminal.open",
             "terminal.close", "terminal.restart", "terminal.resize", "terminal.subscribe", "terminal.unsubscribe",
             "diff.subscribe", "diff.unsubscribe", "diff.file", "account.list", "account.create", "account.rename",
             "account.remove", "account.refresh", "account.login", "account.loginSubmitCode", "account.loginCancel",
             "session.setAccount", "project.setDefaultAccount", "project.setDefault", "account.setDefault", "agent.setSettings", "project.setAgentDefaults",
             "pairing.approve", "pairing.deny", "device.list", "device.revoke", "remote.status", "remote.configure", "remote.interfaces",
             "invitation.create", "invitation.cancel", "daemon.shutdown", "host.checkAccess", "sub", "unsub"],
    ]
}

/// `Project`'s and `Snapshot`'s encoded keys, pinned per version.
extension WireSurfaceTests {
    /// `Project`'s and `Snapshot`'s encoded keys with every field set; pinned from version 35, which added their
    /// `slashCommands` (#197).
    static let projectAndSnapshotFields: [Int: [String: [String]]] = [
        35: [
            "Project": ["agentDefaults", "defaultAccountID", "id", "isGitRepository", "name", "path", "slashCommands", "tint", "trustedConfigHash"],
            "Snapshot": ["accounts", "defaultAccountID", "modelCatalog", "projectGrouping", "projects", "sessions", "slashCommands", "usage"],
        ],
        36: [
            "Project": ["agentDefaults", "defaultAccountID", "id", "isGitRepository", "name", "path", "slashCommands", "tint", "trustedConfigHash"],
            "Snapshot": ["accounts", "defaultAccountID", "modelCatalog", "projectGrouping", "projects", "sessions", "slashCommands", "usage"],
        ],
        37: [
            "Project": ["agentDefaults", "defaultAccountID", "id", "isGitRepository", "name", "path", "slashCommands", "tint", "trustedConfigHash"],
            "Snapshot": ["accounts", "defaultAccountID", "modelCatalog", "projectGrouping", "projects", "sessions", "slashCommands", "usage"],
        ],
        38: [
            "Project": ["agentDefaults", "defaultAccountID", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint", "trustedConfigHash"],
            "Snapshot": ["accounts", "defaultAccountID", "modelCatalog", "projectGrouping", "projects", "sessions", "slashCommands", "usage"],
        ],
        39: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "modelCatalogs", "projectGrouping", "projects", "providers", "sessions",
                "slashCommands", "usage",
            ],
        ],
        40: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "modelCatalogs", "projectGrouping", "projects", "providers", "sessions",
                "slashCommands", "usage",
            ],
        ],
        41: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "modelCatalogs", "projectGrouping", "projects", "providers", "sessions",
                "slashCommands", "usage",
            ],
        ],
        42: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "modelCatalogs", "projectGrouping", "projects", "providers", "sessions",
                "slashCommands", "usage",
            ],
        ],
        43: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "modelCatalogs", "projectGrouping", "projects", "providers", "sessions",
                "slashCommands", "usage",
            ],
        ],
        44: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        45: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
    ]

    @Test func currentVersionMatchesItsPinnedProjectAndSnapshotFields() throws {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let project = Project(
            id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "p", path: "/p", isGitRepository: true,
            trustedConfigHash: "hash", tint: "#112233", defaultAccountID: "work", agentDefaults: AgentSettings(model: "m"),
            slashCommands: [.claude: ["deploy"]], homeSessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), defaultProvider: .claude
        )
        let snapshot = Snapshot(
            projects: [project], sessions: [], accounts: [], usage: [:], providers: [ProviderInfo.unknown("x")], modelCatalogs: [.claude: []],
            projectGrouping: .default, defaultAccountID: "work", defaultAccountIDs: [.claude: "work"], slashCommands: [.claude: ["compact"]],
            fullDiskAccess: true
        )
        let current = try ["Project": keys(project), "Snapshot": keys(snapshot)]
        #expect(Self.projectAndSnapshotFields[ProtocolVersion.current] == current)
    }
}
