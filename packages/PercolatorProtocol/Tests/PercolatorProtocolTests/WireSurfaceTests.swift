import CryptoKit
import Foundation
import Testing
@testable import PercolatorProtocol

/// Pins the wire surface of each protocol version. Policy: any change to these lists (or the data-frame layout)
/// bumps `ProtocolVersion.current`; edit the CURRENT version's entry only together with the bump, never retroactively.
@Suite(.timeLimit(.minutes(1))) struct WireSurfaceTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "n", path: "/", isGitRepository: false)
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: project.id, name: "n", workspace: .root, status: .idle,
        agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )
    static let agent = AgentID(host: host, local: "a")
    static let sidebarGroup = GroupID(host: host, local: "g")
    static let terminal = TerminalID(host: host, local: "t")
    static let browserTab = BrowserTabID(host: host, local: "b")
    static let simulatorTab = SimulatorTabID(host: host, local: "sim")
    static let info = TerminalInfo(id: terminal, name: "n", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))

    /// Exhaustive on purpose: adding a case breaks this build, forcing a deliberate edit here.
    static func method(_ request: Request) -> String {
        switch request {
        case .hello: "hello"
        case .projectAdd: "project.add"
        case .hostBrowse: "host.browse"
        case .projectTrust: "project.trust"
        case .projectSetTrust: "project.setTrust"
        case .projectUpdateSetting: "project.updateSetting"
        case .projectBranches: "project.branches"
        case .projectIconImage: "project.iconImage"
        case .projectImportIcon: "project.importIcon"
        case .projectIconCandidates: "project.iconCandidates"
        case .linkPreview: "link.preview"
        case .projectRename: "project.rename"
        case .projectRemove: "project.remove"
        case .sidebarApply: "sidebar.apply"
        case .sessionCreate: "session.create"
        case .sessionFork: "session.fork"
        case .sessionPreviewWorkspace: "session.previewWorkspace"
        case .sessionArchive: "session.archive"
        case .sessionUnarchive: "session.unarchive"
        case .sessionRename: "session.rename"
        case .layoutApply: "layout.apply"
        case .layoutReveal: "layout.reveal"
        case .sessionMarkSeen: "session.markSeen"
        case .browserOpen: "browser.open"
        case .browserSetAppearance: "browser.setAppearance"
        case .browserNavigate: "browser.navigate"
        case .browserBack: "browser.back"
        case .browserForward: "browser.forward"
        case .browserReload: "browser.reload"
        case .browserGeometry: "browser.geometry"
        case .browserInput: "browser.input"
        case .browserZoom: "browser.zoom"
        case .browserControl: "browser.control"
        case .browserViewerAttach: "browser.viewer.attach"
        case .browserNativeAnswer: "browser.native.answer"
        case .browserMediaAttach: "browser.media.attach"
        case .browserMediaDetach: "browser.media.detach"
        case .browserCdp: "browser.cdp"
        case .browserSitesList: "browserSites.list"
        case .browserSitesRevoke: "browserSites.revoke"
        case .browserSitesAnswer: "browserSites.answer"
        case .browserSitesClear: "browserSites.clear"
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
        case .attachmentBegin: "attachment.begin"
        case .attachmentFinish: "attachment.finish"
        case .attachmentCancel: "attachment.cancel"
        case .attachmentRead: "attachment.read"
        case .attachmentDerive: "attachment.derive"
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
        case .filesList: "files.list"
        case .filesRead: "files.read"
        case .filesSearch: "files.search"
        case .filesSubscribe: "files.subscribe"
        case .filesUnsubscribe: "files.unsubscribe"
        case .portsSubscribe: "ports.subscribe"
        case .notificationsSubscribe: "notifications.subscribe"
        case .portsUnsubscribe: "ports.unsubscribe"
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
        case .hostSetSetting: "host.setSetting"
        case .simulatorList: "simulator.list"
        case .simulatorBoot: "simulator.boot"
        case .simulatorShutdown: "simulator.shutdown"
        case .simulatorAttach: "simulator.attach"
        case .simulatorDetach: "simulator.detach"
        case .simulatorControl: "simulator.control"
        case .simulatorInput: "simulator.input"
        case .simulatorScreenshot: "simulator.screenshot"
        case .simulatorSubscribe: "simulator.subscribe"
        case .simulatorUnsubscribe: "simulator.unsubscribe"
        case .simulatorRecover: "simulator.recover"
        case .simulatorButton: "simulator.button"
        case .simulatorRotate: "simulator.rotate"
        case .simulatorErase: "simulator.erase"
        case .simulatorOpenTab: "simulator.openTab"
        case .simulatorSetTabDevice: "simulator.setTabDevice"
        case .simulatorUITree: "simulator.uiTree"
        case .simulatorApp: "simulator.app"
        case .simulatorText: "simulator.text"
        case .simulatorFold: "simulator.fold"
        case .simulatorFrameImage: "simulator.frameImage"
        case .simulatorScreenshotRead: "simulator.screenshot.read"
        case .slotsSubscribe: "slots.subscribe"
        case .slotsUnsubscribe: "slots.unsubscribe"
        case .slotsPrioritize: "slots.prioritize"
        case .slotsCancel: "slots.cancel"
        case .sub: "sub"
        case .unsub: "unsub"
        }
    }

    static func kind(_ response: Response) -> String {
        switch response {
        case .welcome: "welcome"
        case .project: "project"
        case .projectRemoved: "projectRemoved"
        case .sidebarLayout: "sidebarLayout"
        case .defaultAccount: "defaultAccount"
        case .projectTrust: "projectTrust"
        case .session: "session"
        case .sessionCreated: "sessionCreated"
        case .agent: "agent"
        case .workspacePreview: "workspacePreview"
        case .branches: "branches"
        case .projectIconImage: "projectIconImage"
        case .projectIconImported: "projectIconImported"
        case .projectIconCandidates: "projectIconCandidates"
        case .hostDirectory: "hostDirectory"
        case .linkPreview: "linkPreview"
        case .browserTab: "browserTab"
        case .simulators: "simulators"
        case .simulatorScreenshot: "simulatorScreenshot"
        case .simulatorFrameImage: "simulatorFrameImage"
        case .simulatorScreenshotChunk: "simulatorScreenshotChunk"
        case .simulatorAttached: "simulatorAttached"
        case .simulatorTab: "simulatorTab"
        case .simulatorUITree: "simulatorUITree"
        case .browserViewport: "browserViewport"
        case .browserMedia: "browserMedia"
        case .browserSelection: "browserSelection"
        case .browserCdp: "browserCdp"
        case .browserSiteGrants: "browserSiteGrants"
        case .accepted: "accepted"
        case .conversation: "conversation"
        case .history: "history"
        case .taskOutput: "taskOutput"
        case .queueTaken: "queueTaken"
        case .attachmentUpload: "attachmentUpload"
        case .attachment: "attachment"
        case .attachmentData: "attachmentData"
        case .terminal: "terminal"
        case .terminalStream: "terminalStream"
        case .diffSummary: "diffSummary"
        case .diffFile: "diffFile"
        case .fileListing: "fileListing"
        case .fileContent: "fileContent"
        case .fileSearch: "fileSearch"
        case .accounts: "accounts"
        case .account: "account"
        case .accountLoginURL: "accountLoginURL"
        case .pairing: "pairing"
        case .devices: "devices"
        case .remoteStatus: "remoteStatus"
        case .remoteInterfaces: "remoteInterfaces"
        case .invitation: "invitation"
        case .hostAccess: "hostAccess"
        case .slotSnapshot: "slotSnapshot"
        case .failure: "failure"
        }
    }

    static func name(_ event: Event) -> String {
        switch event {
        case .projectUpserted: "project.upserted"
        case .projectRemoved: "project.removed"
        case .sidebar: "sidebar"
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
        case .hostSettingsUpdated: "host.settings"
        case .browserTabState: "browser.tabState"
        case .browserViewer: "browser.viewer"
        case .browserApprovalRequested: "browser.approval"
        case .browserApprovalResolved: "browser.approval.resolved"
        case .layoutRevealed: "layout.revealed"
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
        case .slots: "slots"
        case .filesChanged: "files"
        case .ports: "ports"
        case .simulator: "simulator"
        case .notification: "notification"
        case .browserMediaEnded: "browser.media.ended"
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
        case .notice: "notice"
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
            .notice(AgentNotice(level: .info, text: "")),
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
        46: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged"],
        47: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        48: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        49: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        50: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        51: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        52: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        53: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        54: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        55: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        56: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        57: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        58: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        59: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        60: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        61: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        62: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        63: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        64: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        65: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        66: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        67: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        68: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        69: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        70: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        71: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        72: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        73: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        74: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        75: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        76: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        77: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        78: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        79: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        80: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        81: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        82: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
        83: ["sessionStarted", "userMessage", "messageStarted", "blockStarted", "blockDelta", "assistantBlocks", "toolResult",
             "permissionRequested", "permissionResolved", "turnCompleted", "processExited", "unrecognized", "truncated", "streamDropped", "limitReached", "taskUpdated", "conversationCleared", "queueChanged", "notice"],
    ]

    @Test func currentVersionMatchesItsPinnedAgentEvents() throws {
        #expect(Self.agentEventSurfaces[ProtocolVersion.current] == Self.allAgentEvents().map(Self.agentEventType))
        for event in Self.allAgentEvents() {
            #expect(event.kind == Self.agentEventType(event))
            let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(event)) as? [String: Any]
            #expect(json?["type"] as? String == Self.agentEventType(event))
        }
    }

    static func conversationItemType(_ item: ConversationItem) -> String {
        switch item {
        case .user: "user"
        case .assistant: "assistant"
        case .turnResult: "turnResult"
        case .processExit: "processExit"
        case .notice: "notice"
        case .unrecognized: "unrecognized"
        }
    }

    static func allConversationItems() -> [ConversationItem] {
        [
            .user(UserMessage(id: "u", text: "", parentToolUseID: nil)),
            .assistant(AssistantMessage(id: "m", parentToolUseID: nil, blocks: [])),
            .turnResult(TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)),
            .processExit(ProcessExit(status: 0, signaled: false, message: nil)),
            .notice(AgentNotice(level: .info, text: "")),
            .unrecognized(.null),
        ]
    }

    /// `ConversationItem` wire `type` values; pinning starts at 47 (earlier versions are not recorded).
    static let conversationItemSurfaces: [Int: [String]] = [
        47: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        48: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        49: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        50: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        51: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        52: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        53: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        54: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        55: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        56: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        57: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        58: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        59: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        60: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        61: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        62: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        63: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        64: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        65: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        66: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        67: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        68: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        69: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        70: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        71: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        72: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        73: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        74: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        75: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        76: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        77: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        78: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        79: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        80: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        81: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        82: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        83: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
    ]

    @Test func currentVersionMatchesItsPinnedConversationItems() throws {
        #expect(Self.conversationItemSurfaces[ProtocolVersion.current] == Self.allConversationItems().map(Self.conversationItemType))
        for item in Self.allConversationItems() {
            let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(item)) as? [String: Any]
            #expect(json?["type"] as? String == Self.conversationItemType(item))
        }
    }

    /// `ClientKind` raw values; pinned from version 55 (earlier versions are not recorded).
    static let clientKindSurfaces: [Int: [String]] = [
        55: ["mac", "ios", "cli", "test", "tool"],
        56: ["mac", "ios", "cli", "test", "tool"],
        57: ["mac", "ios", "cli", "test", "tool"],
        58: ["mac", "ios", "cli", "test", "tool"],
        59: ["mac", "ios", "cli", "test", "tool"],
        60: ["mac", "ios", "cli", "test", "tool"],
        61: ["mac", "ios", "cli", "test", "tool"],
        62: ["mac", "ios", "cli", "test", "tool"],
        63: ["mac", "ios", "cli", "test", "tool"],
        64: ["mac", "ios", "cli", "test", "tool"],
        65: ["mac", "ios", "cli", "test", "tool"],
        66: ["mac", "ios", "cli", "test", "tool"],
        67: ["mac", "ios", "cli", "test", "tool"],
        68: ["mac", "ios", "cli", "test", "tool"],
        69: ["mac", "ios", "cli", "test", "tool"],
        70: ["mac", "ios", "cli", "test", "tool"],
        71: ["mac", "ios", "cli", "test", "tool"],
        72: ["mac", "ios", "cli", "test", "tool"],
        73: ["mac", "ios", "cli", "test", "tool"],
        74: ["mac", "ios", "cli", "test", "tool"],
        75: ["mac", "ios", "cli", "test", "tool"],
        76: ["mac", "ios", "cli", "test", "tool"],
        77: ["mac", "ios", "cli", "test", "tool"],
        78: ["mac", "ios", "cli", "test", "tool"],
        79: ["mac", "ios", "cli", "test", "tool"],
        80: ["mac", "ios", "cli", "test", "tool"],
        81: ["mac", "ios", "cli", "test", "tool"],
        82: ["mac", "ios", "cli", "test", "tool"],
        83: ["mac", "ios", "cli", "test", "tool"],
    ]

    @Test func currentVersionMatchesItsPinnedClientKinds() throws {
        #expect(Self.clientKindSurfaces[ProtocolVersion.current] == ClientKind.allCases.map(\.rawValue))
        for kind in ClientKind.allCases {
            let hello = Hello(protocolVersion: 0, clientKind: kind)
            let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(hello)) as? [String: Any]
            #expect(json?["clientKind"] as? String == kind.rawValue)
        }
    }

    /// `NotificationKind` raw values (`notifications.subscribe` kinds, `notification` events) per version (#177).
    static let notificationKindSurfaces: [Int: [String]] = [
        59: ["waiting", "finished", "stopped", "limitReached", "limitReset"],
        60: ["waiting", "finished", "stopped", "limitReached", "limitReset"],
        61: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        62: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        63: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        64: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        65: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        66: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        67: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        68: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        69: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        70: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        71: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        72: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        73: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        74: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        75: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        76: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal"],
        77: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        78: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        79: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        80: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        81: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        82: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        83: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
    ]

    @Test func currentVersionMatchesItsPinnedNotificationKinds() {
        #expect(Self.notificationKindSurfaces[ProtocolVersion.current] == NotificationKind.allCases.map(\.rawValue))
    }

    /// Every `SidebarOp` case, for `sidebar.apply` and its field pins.
    static func allSidebarOps() -> [SidebarOp] {
        [
            .moveProject(project.id, group: sidebarGroup, index: 0), .moveGroup(sidebarGroup, index: 0),
            .createGroup(sidebarGroup, name: "g", index: 0, projectIDs: [project.id]), .renameGroup(sidebarGroup, name: "g"),
            .deleteGroup(sidebarGroup), .moveSession(project.id, session.id, index: 0), .setProjectSort(.alphabetical),
            .setSessionSort(.recentActivity)
        ]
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
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: project.id, key: .tint, user: .remove)),
            .projectBranches(ProjectBranchesParams(projectID: project.id)),
            .projectIconImage(ProjectIconImageParams(projectID: project.id)),
            .projectImportIcon(ImportProjectIconParams(projectID: project.id, data: Data(), ext: "png")),
            .projectIconCandidates(ProjectIconCandidatesParams(projectID: project.id)),
            .linkPreview(LinkPreviewParams(url: "https://example.com")),
            .projectRename(ProjectRenameParams(projectID: project.id, name: "n")),
            .projectRemove(ProjectRemoveParams(projectID: project.id, removeWorktrees: false, force: false)),
            .sidebarApply(SidebarApplyParams(ops: Self.allSidebarOps())),
            .sessionCreate(SessionCreateParams(projectID: project.id, name: "n", workspace: nil)),
            .sessionFork(SessionForkParams(sessionID: session.id, agentID: agent, messageID: "msg_1", workspace: .same, name: "n")),
            .sessionPreviewWorkspace(SessionPreviewParams(projectID: project.id, name: "n", workspace: nil)),
            .sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false)),
            .sessionUnarchive(SessionTarget(sessionID: session.id)),
            .sessionRename(SessionRenameParams(sessionID: session.id, name: "n", branch: "b")),
            .layoutApply(LayoutApplyParams(sessionID: session.id, op: .closeTab(.diff))),
            .layoutReveal(LayoutRevealParams(sessionID: session.id, surface: .diff)),
            .sessionMarkSeen(SessionTarget(sessionID: session.id)),
            .browserOpen(BrowserOpenParams(sessionID: session.id, url: "")),
            .browserSetAppearance(BrowserSetAppearanceParams(tabID: browserTab, appearance: .dark)),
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
            .attachmentBegin(AttachmentBeginParams(agentID: agent, name: "a", mimeType: "text/plain", size: 0)),
            .attachmentFinish(AttachmentUploadTarget(uploadID: 1)),
            .attachmentCancel(AttachmentUploadTarget(uploadID: 1)),
            .attachmentRead(AttachmentReadParams(agentID: agent, id: AttachmentID(hashing: Data()))),
            .attachmentDerive(AttachmentDeriveParams(agentID: agent, id: AttachmentID(hashing: Data()), imageSize: .medium)),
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
            .filesList(FilePathParams(sessionID: session.id, path: "")),
            .filesRead(FilePathParams(sessionID: session.id, path: "a")),
            .filesSearch(FileSearchParams(sessionID: session.id, query: "a")),
            .filesSubscribe(SessionTarget(sessionID: session.id)),
            .filesUnsubscribe(SessionTarget(sessionID: session.id)),
            .portsSubscribe(SessionTarget(sessionID: session.id)),
            .portsUnsubscribe(SessionTarget(sessionID: session.id)),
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
            .pairingApprove(id: "p"),
            .pairingDeny(id: "p"),
            .deviceList,
            .deviceRevoke(id: "d-00000000"),
            .remoteStatus,
            .remoteConfigure(RemoteConfigureParams(enabled: true)), .remoteInterfaces,
            .invitationCreate, .invitationCancel(id: "i"),
            .daemonShutdown(DaemonShutdownParams(restart: true)),
            .hostCheckAccess,
            .hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(false))),
            .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.waiting], viewing: [session.id])),
            .slotsSubscribe, .slotsUnsubscribe,
            .slotsPrioritize(SlotPrioritizeParams(sessionID: SlotsWireTests.session, minutes: 30)),
            .slotsCancel(SlotCancelParams(jobID: "build:1")),
            .sub(.session(session.id)),
            .unsub(.session(session.id)),
            .simulatorList(SessionTarget(sessionID: session.id)),
            .simulatorBoot(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorShutdown(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorAttach(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorDetach(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorControl(SimulatorControlParams(sessionID: session.id, udid: "U", setting: .appearance, value: "dark")),
            .simulatorInput(SimulatorInputParams(sessionID: session.id, udid: "U", seq: 1, events: [])),
            .simulatorScreenshot(SimulatorScreenshotParams(sessionID: session.id, udid: "U", attachTo: nil)),
            .simulatorSubscribe(SessionTarget(sessionID: session.id)),
            .simulatorUnsubscribe(SessionTarget(sessionID: session.id)),
            .simulatorRecover(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorButton(SimulatorButtonParams(sessionID: session.id, udid: "U", button: .home)),
            .simulatorRotate(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorErase(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorOpenTab(SimulatorOpenTabParams(sessionID: session.id)),
            .simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: session.id, tabID: simulatorTab, udid: "U")),
            .simulatorUITree(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorApp(SimulatorAppParams(sessionID: session.id, udid: "U", action: .launch, value: "b")),
            .simulatorText(SimulatorTextParams(sessionID: session.id, udid: "U", text: "t", keys: ["return"])),
            .browserNavigate(BrowserNavigateParams(tabID: browserTab, url: "https://example.com/")),
            .browserBack(BrowserTabTarget(tabID: browserTab)),
            .browserForward(BrowserTabTarget(tabID: browserTab)),
            .browserReload(BrowserTabTarget(tabID: browserTab)),
            .browserGeometry(BrowserGeometryParams(tabID: browserTab, w: 800, h: 600, scale: 2)),
            .browserInput(BrowserInputParams(tabID: browserTab, args: ["type": "mouse", "phase": "down", "x": "1", "y": "2"])),
            .browserZoom(BrowserZoomParams(tabID: browserTab, level: 1)),
            .browserControl(BrowserTabTarget(tabID: browserTab)),
            .simulatorFold(SimulatorFoldParams(sessionID: session.id, udid: "U", angle: 90)),
            .simulatorFrameImage(SimulatorFrameImageParams(sessionID: session.id, udid: "U", frameID: "f")),
            .simulatorScreenshotRead(SimulatorScreenshotReadParams(sessionID: session.id, udid: "U", id: "a", offset: 0, length: 1)),
            .browserViewerAttach(BrowserViewerAttachParams(tabID: browserTab, attached: true)),
            .browserNativeAnswer(BrowserNativeAnswerParams(tabID: browserTab, id: 1, answer: .index(0))),
            .browserMediaAttach(BrowserMediaAttachParams(tabID: browserTab, maxPixels: 4096, maxFps: 30, codecs: [.h264])),
            .browserMediaDetach(BrowserMediaDetachParams(tabID: browserTab)),
            .browserCdp(BrowserCdpParams(tabID: browserTab, method: "Runtime.evaluate", params: .object(["expression": .string("1")]))),
            .browserSitesList(BrowserSitesProject(project: "/p")),
            .browserSitesRevoke(BrowserSitesRevokeParams(project: "/p", site: "example.com")),
            .browserSitesAnswer(BrowserSitesAnswerParams(requestID: "r", answer: .allowOnce)),
            .browserSitesClear(BrowserSitesClearParams(project: "/p", site: "example.com")),
        ]
    }

    static func allResponses() -> [Response] {
        [
            .welcome(Welcome(protocolVersion: 0, daemonVersion: "", hostID: host, snapshot: Snapshot(projects: [], sessions: []), seq: 0)),
            .project(project),
            .projectRemoved(ProjectRemoval(projectID: project.id, keptWorktrees: [])),
            .sidebarLayout(SidebarLayout(entries: [.project(project.id)])),
            .defaultAccount(DefaultAccount(accountID: nil)),
            .projectTrust(ProjectTrustStatus(projectID: project.id, state: .noCommands, hash: nil, items: [])),
            .session(session),
            .sessionCreated(SessionCreated(session: session, promptError: nil)),
            .agent(Agent(id: agent, conversationID: nil, previousConversationIDs: [])),
            .workspacePreview(WorkspacePreview(kind: .worktree, branch: "b", directoryName: "d")),
            .branches(ProjectBranches(branches: [BranchInfo(name: "main")], defaultBase: "HEAD")),
            .projectIconImage(ProjectIconImage(data: Data(), type: "png", token: "t")),
            .projectIconImported(ImportProjectIconResult(path: "icon.png")),
            .projectIconCandidates(ProjectIconCandidates(candidates: [IconCandidate(path: "a.png", kind: .file, token: "t")])),
            .hostDirectory(HostDirectory(path: "/", home: "/", parent: nil, entries: [], places: [], projectFolders: [])),
            .linkPreview(LinkPreview(url: "https://example.com", kind: .generic, title: "t", fetchedAt: Date(timeIntervalSince1970: 0))),
            .browserTab(browserTab),
            .simulators([SimulatorDevice(udid: "U", name: "n", runtime: "r", state: .booted, isAvailable: true)]),
            .simulatorScreenshot(SimulatorScreenshot(png: Data([1]), attachmentID: nil)),
            .simulatorAttached(SimulatorAttached(udid: "U", streamID: SimulatorWire.streamFlag | 1, width: 1, height: 2, orientationDegrees: 0, ringName: nil)),
            .simulatorTab(simulatorTab),
            .simulatorUITree(SimulatorUITree(width: 1, height: 2, elements: [])),
            .simulatorFrameImage(SimulatorFrameImage(png: Data([1]))),
            .simulatorScreenshotChunk(SimulatorScreenshotChunk(data: Data([1]), total: 1)),
            .browserViewport(BrowserViewport(w: 800, h: 600, scale: 2)),
            .browserMedia(BrowserMediaAttached(streamID: SimulatorWire.streamFlag | 1, epoch: 1)),
            .browserSelection(BrowserSelection(text: "")),
            .browserCdp(BrowserCdpResult(result: .object([:]))),
            .browserSiteGrants(BrowserSiteGrantList(grants: [BrowserSiteGrant(site: "example.com", decision: .allow)], persisted: true)),
            .accepted,
            .conversation(ConversationSnapshot(agentID: agent, conversation: Conversation(), seq: 0)),
            .history(AgentHistoryPage(agentID: agent, firstIndex: 0, items: [], toolResults: [:], hasMore: false)),
            .taskOutput(TaskOutput(text: "", nextOffset: 0, running: false, truncated: false)),
            .queueTaken(QueueTaken(text: "")),
            .attachmentUpload(AttachmentUpload(uploadID: 1)),
            .attachment(AttachmentInfo(id: AttachmentID(hashing: Data()), name: "a", kind: .file, mimeType: "text/plain", size: 0)),
            .attachmentData(AttachmentData(info: AttachmentInfo(id: AttachmentID(hashing: Data()), name: "a", kind: .file, mimeType: "text/plain", size: 0), data: Data())),
            .terminal(info),
            .terminalStream(TerminalSubscription(terminalID: terminal, streamID: 1, replayStart: 0, replayEnd: 0, cols: 80, rows: 24, info: info)),
            .diffSummary(DiffSummary(sessionID: session.id, revision: 0, base: nil, files: [], truncated: false)),
            .diffFile(DiffFile(sessionID: session.id, path: "a", hash: "h", isBinary: false, tooLarge: false, hunks: [])),
            .fileListing(FileListing(entries: [])), .fileContent(.binary(size: 0)), .fileSearch(FileSearchResult(paths: [], truncated: false)),
            .accounts([]),
            .account(Account(id: "default", label: "Default", createdAt: Date(timeIntervalSince1970: 0))),
            .accountLoginURL("https://claude.ai/oauth/authorize"),
            .pairing(PairingInfo(id: "p", code: "123456", deviceName: nil, expiresAt: Date(timeIntervalSince1970: 0))),
            .devices([]),
            .remoteStatus(RemoteStatus(enabled: false, listening: [], failure: nil, connections: 0)),
            .remoteInterfaces([RemoteInterface(name: "en0", address: "192.168.1.5", label: "Wi-Fi", kind: .wifi)]),
            .invitation(Invitation(id: "i", link: "percolator://pair", urls: [], hostKey: "k", expiresAt: Date(timeIntervalSince1970: 0))),
            .hostAccess(HostAccess(fullDiskAccess: false)),
            .slotSnapshot(SlotsWireTests.snapshot),
            .failure(ProtocolError(code: .internalError, message: "")),
        ]
    }

    static func allEvents() -> [Event] {
        [
            .projectUpserted(project), .projectRemoved(ProjectRemoved(projectID: project.id)), .sidebar(SidebarLayout(entries: [.project(project.id)])), .accountsDefault(DefaultAccount(accountID: nil)),
            .sessionUpserted(session), .accountsUpdated([]),
            .usageUpdated([:]), .modelCatalogUpdated(provider: .claude, models: []), .slashCommandsUpdated(provider: .claude, names: []),
            .providersUpdated([]),
            .accountLoginNeedsCode(AccountTarget(accountID: "a")), .accountLoginResult(AccountLoginResult(accountID: "a", ok: true)),
            .pairingRequested(PairingInfo(id: "p", code: "123456", deviceName: "iPhone", expiresAt: Date(timeIntervalSince1970: 0))),
            .pairingResult(PairingResult(id: "p", outcome: .approved)), .devicesUpdated([]),
            .invitationResult(InvitationResult(id: "i", outcome: .paired)), .remoteStatusUpdated(RemoteStatus(enabled: false, listening: [], connections: 0)),
            .hostAccessUpdated(HostAccess(fullDiskAccess: true)), .daemonStopping(DaemonStopping(restart: false)),
            .hostSettingsUpdated(HostSettingsWireTests.sample),
            .browserTabState(BrowserTabState(sessionID: session.id, tab: BrowserTab(id: browserTab, url: ""))),
            .browserViewer(BrowserViewerEvent(sessionID: session.id, tabID: browserTab, kind: .cursor(2))),
            .browserApprovalRequested(BrowserApprovalRequest(id: "r", sessionID: session.id, tabID: browserTab, project: "/p", site: "example.com", url: "https://example.com/", firstGrant: true)),
            .browserApprovalResolved("r"),
            .layoutRevealed(LayoutRevealParams(sessionID: session.id, surface: .diff)),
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
            .slots(SlotsWireTests.snapshot),
            .filesChanged(FilesChanged(sessionID: session.id, dirs: [""])),
            .ports(PortsSnapshot(sessionID: session.id, servers: [])),
            .simulator(SimulatorState(sessionID: session.id, devices: [], attached: [])),
            .notification(NotificationsWireTests.sample),
            .browserMediaEnded(BrowserMediaEnded(tabID: browserTab, streamID: SimulatorWire.streamFlag | 1, reason: .detached)),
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
        46: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "hostDirectory", "linkPreview",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        47: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "hostDirectory", "linkPreview",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        48: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "hostDirectory", "linkPreview",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        49: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "hostDirectory", "linkPreview",
             "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        50: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "hostDirectory", "linkPreview",
             "browserTab", "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        51: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "hostDirectory", "linkPreview",
             "browserTab", "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        52: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "accepted", "conversation", "history", "taskOutput", "queueTaken", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        53: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        54: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        55: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        56: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        57: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        58: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        59: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        60: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        61: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        62: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        63: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        64: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        65: ["welcome", "project", "projectRemoved", "projectGrouping", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        66: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        67: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        68: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        69: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "browserViewport", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        70: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "browserViewport", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        71: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "browserViewport", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        72: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "browserViewport", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        73: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "browserViewport", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        74: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree",
             "browserViewport", "browserMedia", "browserSelection", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        75: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "simulatorFrameImage",
             "browserViewport", "browserMedia", "browserSelection", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        76: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "simulatorFrameImage",
             "browserViewport", "browserMedia", "browserSelection", "browserCdp", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        77: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "simulatorFrameImage",
             "browserViewport", "browserMedia", "browserSelection", "browserCdp", "browserSiteGrants", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        78: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "portOpened", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "simulatorFrameImage", "simulatorScreenshotChunk",
             "browserViewport", "browserMedia", "browserSelection", "browserCdp", "browserSiteGrants", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        79: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "simulatorFrameImage", "simulatorScreenshotChunk",
             "browserViewport", "browserMedia", "browserSelection", "browserCdp", "browserSiteGrants", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        80: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "simulatorFrameImage", "simulatorScreenshotChunk",
             "browserViewport", "browserMedia", "browserSelection", "browserCdp", "browserSiteGrants", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        81: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "simulatorFrameImage", "simulatorScreenshotChunk",
             "browserViewport", "browserMedia", "browserSelection", "browserCdp", "browserSiteGrants", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        82: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "simulatorFrameImage", "simulatorScreenshotChunk",
             "browserViewport", "browserMedia", "browserSelection", "browserCdp", "browserSiteGrants", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
        83: ["welcome", "project", "projectRemoved", "sidebarLayout", "defaultAccount", "projectTrust", "session", "sessionCreated", "agent", "workspacePreview", "branches", "projectIconImage", "projectIconImported", "projectIconCandidates", "hostDirectory", "linkPreview",
             "browserTab", "simulators", "simulatorScreenshot", "simulatorAttached", "simulatorTab", "simulatorUITree", "simulatorFrameImage", "simulatorScreenshotChunk",
             "browserViewport", "browserMedia", "browserSelection", "browserCdp", "browserSiteGrants", "accepted", "conversation", "history", "taskOutput", "queueTaken", "attachmentUpload", "attachment", "attachmentData", "terminal", "terminalStream", "diffSummary", "diffFile", "fileListing", "fileContent", "fileSearch", "accounts", "account",
             "accountLoginURL", "pairing", "devices", "remoteStatus", "remoteInterfaces", "invitation", "hostAccess", "slotSnapshot", "failure"],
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
        46: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        47: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        48: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        49: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        50: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        51: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        52: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        53: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        54: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        55: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        56: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        57: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        58: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        59: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        60: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        61: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        62: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        63: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        64: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping"],
        65: ["project.upserted", "project.removed", "projects.order", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings"],
        66: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings"],
        67: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings"],
        68: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings"],
        69: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState"],
        70: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState"],
        71: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer"],
        72: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer"],
        73: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer"],
        74: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer"],
        75: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer"],
        76: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer"],
        77: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer", "browser.approval", "browser.approval.resolved"],
        78: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer", "browser.approval", "browser.approval.resolved"],
        79: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer", "browser.approval", "browser.approval.resolved"],
        80: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer", "browser.approval", "browser.approval.resolved"],
        81: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer", "browser.approval", "browser.approval.resolved", "layout.revealed"],
        82: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer", "browser.approval", "browser.approval.resolved", "layout.revealed"],
        83: ["project.upserted", "project.removed", "sidebar", "accounts.default", "session.upserted", "accounts", "usage", "modelCatalog", "slashCommands", "providers", "account.loginNeedsCode", "account.loginResult", "pairing.requested", "pairing.result", "devices", "invitation.result", "remote.status", "host.access", "daemon.stopping",
             "host.settings", "browser.tabState", "browser.viewer", "browser.approval", "browser.approval.resolved", "layout.revealed"],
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
        46: ["req", "res", "evt", "stream", "tnote", "diff", "slots"],
        47: ["req", "res", "evt", "stream", "tnote", "diff", "slots"],
        48: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files"],
        49: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files"],
        50: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files"],
        51: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files"],
        52: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files"],
        53: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files"],
        54: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports"],
        55: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports"],
        56: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed"],
        57: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed"],
        58: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed"],
        59: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed", "notification"],
        60: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed", "notification"],
        61: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed", "notification"],
        62: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed", "notification"],
        63: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed", "notification"],
        64: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed", "notification"],
        65: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed", "notification"],
        66: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "portClosed", "notification"],
        67: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification"],
        68: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification"],
        69: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification"],
        70: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification"],
        71: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification"],
        72: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification"],
        73: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification"],
        74: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification", "browser.media.ended"],
        75: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification", "browser.media.ended"],
        76: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification", "browser.media.ended"],
        77: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification", "browser.media.ended"],
        78: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "portClosed", "notification", "browser.media.ended"],
        79: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "notification", "browser.media.ended"],
        80: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "notification", "browser.media.ended"],
        81: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "notification", "browser.media.ended"],
        82: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "notification", "browser.media.ended"],
        83: ["req", "res", "evt", "stream", "tnote", "diff", "slots", "files", "ports", "simulator", "notification", "browser.media.ended"],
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
        46: [96, 96, 96],
        47: [96, 96, 96],
        48: [96, 96, 96],
        49: [96, 96, 96],
        50: [96, 96, 96],
        51: [96, 96, 96],
        52: [96, 96, 96],
        53: [96, 96, 96],
        54: [96, 96, 96],
        55: [96, 96, 96],
        56: [96, 96, 96],
        57: [96, 96, 96],
        58: [96, 96, 96],
        59: [96, 96, 96],
        60: [96, 96, 96],
        61: [96, 96, 96],
        62: [96, 96, 96],
        63: [96, 96, 96],
        64: [96, 96, 96],
        65: [96, 96, 96],
        66: [96, 96, 96],
        67: [96, 96, 96],
        68: [96, 96, 96],
        69: [96, 96, 96],
        70: [96, 96, 96],
        71: [96, 96, 96],
        72: [96, 96, 96],
        73: [96, 96, 96],
        74: [96, 96, 96],
        75: [96, 96, 96],
        76: [96, 96, 96],
        77: [96, 96, 96],
        78: [96, 96, 96],
        79: [96, 96, 96],
        80: [96, 96, 96],
        81: [96, 96, 96],
        82: [96, 96, 96],
        83: [96, 96, 96],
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
        46: ["expired": 1, "used": 2, "invalid": 3],
        47: ["expired": 1, "used": 2, "invalid": 3],
        48: ["expired": 1, "used": 2, "invalid": 3],
        49: ["expired": 1, "used": 2, "invalid": 3],
        50: ["expired": 1, "used": 2, "invalid": 3],
        51: ["expired": 1, "used": 2, "invalid": 3],
        52: ["expired": 1, "used": 2, "invalid": 3],
        53: ["expired": 1, "used": 2, "invalid": 3],
        54: ["expired": 1, "used": 2, "invalid": 3],
        55: ["expired": 1, "used": 2, "invalid": 3],
        56: ["expired": 1, "used": 2, "invalid": 3],
        57: ["expired": 1, "used": 2, "invalid": 3],
        58: ["expired": 1, "used": 2, "invalid": 3],
        59: ["expired": 1, "used": 2, "invalid": 3],
        60: ["expired": 1, "used": 2, "invalid": 3],
        61: ["expired": 1, "used": 2, "invalid": 3],
        62: ["expired": 1, "used": 2, "invalid": 3],
        63: ["expired": 1, "used": 2, "invalid": 3],
        64: ["expired": 1, "used": 2, "invalid": 3],
        65: ["expired": 1, "used": 2, "invalid": 3],
        66: ["expired": 1, "used": 2, "invalid": 3],
        67: ["expired": 1, "used": 2, "invalid": 3],
        68: ["expired": 1, "used": 2, "invalid": 3],
        69: ["expired": 1, "used": 2, "invalid": 3],
        70: ["expired": 1, "used": 2, "invalid": 3],
        71: ["expired": 1, "used": 2, "invalid": 3],
        72: ["expired": 1, "used": 2, "invalid": 3],
        73: ["expired": 1, "used": 2, "invalid": 3],
        74: ["expired": 1, "used": 2, "invalid": 3],
        75: ["expired": 1, "used": 2, "invalid": 3],
        76: ["expired": 1, "used": 2, "invalid": 3],
        77: ["expired": 1, "used": 2, "invalid": 3],
        78: ["expired": 1, "used": 2, "invalid": 3],
        79: ["expired": 1, "used": 2, "invalid": 3],
        80: ["expired": 1, "used": 2, "invalid": 3],
        81: ["expired": 1, "used": 2, "invalid": 3],
        82: ["expired": 1, "used": 2, "invalid": 3],
        83: ["expired": 1, "used": 2, "invalid": 3],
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

    static func surfaceKind(_ surface: Surface) -> String {
        switch surface {
        case .agent: "agent"
        case .diff: "diff"
        case .terminal: "terminal"
        case .tasks: "tasks"
        case .settings: "settings"
        case .home: "home"
        case .files: "files"
        case .browser: "browser"
        case .simulator: "simulator"
        case .unknown(let kind, _, _): kind
        }
    }

    static func allSurfaces() -> [Surface] {
        [.agent(agent), .diff, .terminal(terminal), .tasks(agent), .settings, .home, .files, .browser(browserTab), .simulator(simulatorTab)]
    }

    /// Layout surface kinds; pinned from version 24 (a kind a peer doesn't know is kept as `.unknown`).
    static let surfaceKinds: [Int: [String]] = Dictionary(
        uniqueKeysWithValues: (24...37).map { ($0, ["agent", "diff", "terminal", "tasks"]) }
    ).merging([38: ["agent", "diff", "terminal", "tasks", "settings"], 39: ["agent", "diff", "terminal", "tasks", "settings", "home"], 40: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        41: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        42: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        43: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        44: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        45: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        46: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        47: ["agent", "diff", "terminal", "tasks", "settings", "home"],
        48: ["agent", "diff", "terminal", "tasks", "settings", "home", "files"],
        49: ["agent", "diff", "terminal", "tasks", "settings", "home", "files"],
        50: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        51: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        52: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        53: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        54: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        55: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        56: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        57: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        58: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        59: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        60: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        61: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        62: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        63: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        64: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        65: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        66: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser"],
        67: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        68: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        69: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        70: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        71: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        72: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        73: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        74: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        75: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        76: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        77: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        78: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        79: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        80: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        81: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        82: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        83: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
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
            Set(Self.envelopeSurfaces.keys), Set(Self.dataHeaderLengths.keys), Set(Self.dataHeaderGolden.keys), Set(Self.uploadFrameGolden.keys),
            Set(Self.agentEventSurfaces.keys), Set(Self.errorCodeSurfaces.keys), Set(Self.handshakeMessageLengths.keys),
            Set(Self.invitedHandshakeMessageLengths.keys), Set(Self.invitationRefusalBytes.keys), Set(Self.surfaceKinds.keys),
            Set(Self.accountUsageFieldSurfaces.keys), Set(Self.messageFieldSurfaces.keys), Set(Self.providerFieldSurfaces.keys),
            Set(Self.conversationItemSurfaces.keys), Set(Self.clientKindSurfaces.keys), Set(Self.notificationKindSurfaces.keys),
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

/// Tables kept out of the suite's body (SwiftLint `type_body_length`).
extension WireSurfaceTests {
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
        46: [64, 96, 96],
        47: [64, 96, 96],
        48: [64, 96, 96],
        49: [64, 96, 96],
        50: [64, 96, 96],
        51: [64, 96, 96],
        52: [64, 96, 96],
        53: [64, 96, 96],
        54: [64, 96, 96],
        55: [64, 96, 96],
        56: [64, 96, 96],
        57: [64, 96, 96],
        58: [64, 96, 96],
        59: [64, 96, 96],
        60: [64, 96, 96],
        61: [64, 96, 96],
        62: [64, 96, 96],
        63: [64, 96, 96],
        64: [64, 96, 96],
        65: [64, 96, 96],
        66: [64, 96, 96],
        67: [64, 96, 96],
        68: [64, 96, 96],
        69: [64, 96, 96],
        70: [64, 96, 96],
        71: [64, 96, 96],
        72: [64, 96, 96],
        73: [64, 96, 96],
        74: [64, 96, 96],
        75: [64, 96, 96],
        76: [64, 96, 96],
        77: [64, 96, 96],
        78: [64, 96, 96],
        79: [64, 96, 96],
        80: [64, 96, 96],
        81: [64, 96, 96],
        82: [64, 96, 96],
        83: [64, 96, 96],
    ]
}
