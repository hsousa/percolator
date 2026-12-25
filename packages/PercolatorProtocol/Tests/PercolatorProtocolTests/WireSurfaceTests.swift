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
        case .projectTrustFile: "project.trustFile"
        case .projectUpdateSetting: "project.updateSetting"
        case .projectSetPanelSetting: "project.setPanelSetting"
        case .projectBranches: "project.branches"
        case .projectIconImage: "project.iconImage"
        case .projectImportIcon: "project.importIcon"
        case .projectIconCandidates: "project.iconCandidates"
        case .projectEmptyWorktreePool: "project.emptyWorktreePool"
        case .diskUsage: "disk.usage"
        case .diskReclaim: "disk.reclaim"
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
        case .sessionReport: "session.report"
        case .sessionSpawn: "session.spawn"
        case .sessionPlan: "session.plan"
        case .sessionPlanAnswer: "session.plan.answer"
        case .sessionList: "session.list"
        case .sessionSend: "session.send"
        case .heldMessageAnswer: "session.heldMessage.answer"
        case .sessionRevokePlan: "session.revokePlan"
        case .sessionDetach: "session.detach"
        case .sessionStop: "session.stop"
        case .layoutApply: "layout.apply"
        case .layoutReveal: "layout.reveal"
        case .sessionMarkSeen: "session.markSeen"
        case .sessionRunSetup: "session.runSetup"
        case .sessionVisible: "session.visible"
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
        case .browserInspectorOpen: "browser.inspector.open"
        case .browserInspectorClose: "browser.inspector.close"
        case .personApprovalAnswer: "person.approval.answer"
        case .agentPrompt: "agent.prompt"
        case .agentInterrupt: "agent.interrupt"
        case .agentRespond: "agent.respond"
        case .agentSubscribe: "agent.subscribe"
        case .agentUnsubscribe: "agent.unsubscribe"
        case .agentHistory: "agent.history"
        case .historySearch: "history.search"
        case .historyRead: "history.read"
        case .agentClear: "agent.clear"
        case .agentCreate: "agent.create"
        case .agentClose: "agent.close"
        case .agentReopen: "agent.reopen"
        case .agentRename: "agent.rename"
        case .agentSetProvider: "agent.setProvider"
        case .agentCompact: "agent.compact"
        case .agentQueueSendNow: "agent.queueSendNow"
        case .agentQueueCancel: "agent.queueCancel"
        case .agentQueueTake: "agent.queueTake"
        case .attachmentBegin: "attachment.begin"
        case .attachmentFinish: "attachment.finish"
        case .attachmentCancel: "attachment.cancel"
        case .attachmentRead: "attachment.read"
        case .attachmentDerive: "attachment.derive"
        case .attachmentMovePending: "attachment.movePending"
        case .attachmentDiscardPending: "attachment.discardPending"
        case .taskOutput: "task.output"
        case .taskStop: "task.stop"
        case .terminalOpen: "terminal.open"
        case .terminalClose: "terminal.close"
        case .terminalRestart: "terminal.restart"
        case .terminalResize: "terminal.resize"
        case .terminalTheme: "terminal.theme"
        case .terminalSubscribe: "terminal.subscribe"
        case .terminalUnsubscribe: "terminal.unsubscribe"
        case .diffSubscribe: "diff.subscribe"
        case .diffUnsubscribe: "diff.unsubscribe"
        case .diffFile: "diff.file"
        case .diffBlob: "diff.blob"
        case .diffCommit: "diff.commit"
        case .filesList: "files.list"
        case .filesRead: "files.read"
        case .filesSearch: "files.search"
        case .filesSubscribe: "files.subscribe"
        case .filesUnsubscribe: "files.unsubscribe"
        case .filesReadRange: "files.readRange"
        case .filesWatch: "files.watch"
        case .filesUnwatch: "files.unwatch"
        case .editorOpen: "editor.open"
        case .editorEdit: "editor.edit"
        case .editorClose: "editor.close"
        case .editorSaveCopy: "editor.saveCopy"
        case .editorSelect: "editor.select"
        case .editorSelection: "editor.selection"
        case .previewOpen: "preview.open"
        case .panelOpen: "panel.open"
        case .panelSetState: "panel.setState"
        case .panelAct: "panel.act"
        case .panelView: "panel.view"
        case .panelTrust: "panel.trust"
        case .panelRefresh: "panel.refresh"
        case .panelList: "panel.list"
        case .panelCatalog: "panel.catalog"
        case .panelCustomize: "panel.customize"
        case .panelCompare: "panel.compare"
        case .panelKeepCustomized: "panel.keepCustomized"
        case .panelResetToBundled: "panel.resetToBundled"
        case .panelCheck: "panel.check"
        case .panelRenderAnswer: "panel.render.answer"
        case .portsSubscribe: "ports.subscribe"
        case .notificationsSubscribe: "notifications.subscribe"
        case .clientActivity: "client.activity"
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
        case .projectSetPlanApproval: "project.setPlanApproval"
        case .projectSetUITestsScreen: "project.setUITestsScreen"
        case .accountSetDefault: "account.setDefault"
        case .usageRefresh: "usage.refresh"
        case .slashCommandUsed: "slashCommands.used"
        case .agentSetSettings: "agent.setSettings"
        case .pairingApprove: "pairing.approve"
        case .pairingDeny: "pairing.deny"
        case .deviceList: "device.list"
        case .deviceRevoke: "device.revoke"
        case .pushRegister: "push.register"
        case .pushUnregister: "push.unregister"
        case .pushTest: "push.test"
        case .remoteStatus: "remote.status"
        case .remoteConfigure: "remote.configure"
        case .remoteInterfaces: "remote.interfaces"
        case .invitationCreate: "invitation.create"
        case .invitationCancel: "invitation.cancel"
        case .daemonShutdown: "daemon.shutdown"
        case .daemonCancelDrain: "daemon.cancelDrain"
        case .hostCheckAccess: "host.checkAccess"
        case .vmImageStatus: "vmImage.status"
        case .vmImageSetup: "vmImage.setup"
        case .vmImageCancel: "vmImage.cancel"
        case .vmImageDelete: "vmImage.delete"
        case .projectSetXcode: "project.setXcode"
        case .sessionSetXcode: "session.setXcode"
        case .xcodeList: "xcode.list"
        case .providersCheck: "providers.check"
        case .hostSetSetting: "host.setSetting"
        case .hostSetUserShims: "host.setUserShims"
        case .simulatorList: "simulator.list"
        case .simulatorBoot: "simulator.boot"
        case .simulatorShutdown: "simulator.shutdown"
        case .simulatorAttach: "simulator.attach"
        case .simulatorDetach: "simulator.detach"
        case .simulatorControl: "simulator.control"
        case .simulatorInput: "simulator.input"
        case .simulatorPointer: "simulator.pointer"
        case .simulatorScreenshot: "simulator.screenshot"
        case .simulatorSubscribe: "simulator.subscribe"
        case .simulatorUnsubscribe: "simulator.unsubscribe"
        case .simulatorRecover: "simulator.recover"
        case .simulatorButton: "simulator.button"
        case .simulatorRotate: "simulator.rotate"
        case .simulatorErase: "simulator.erase"
        case .simulatorOpenTab: "simulator.openTab"
        case .simulatorSetTabDevice: "simulator.setTabDevice"
        case .simulatorKeep: "simulator.keep"
        case .simulatorServices: "simulator.services"
        case .projectSimulatorServices: "project.simulatorServices"
        case .projectSettings: "project.settings"
        case .simulatorUITree: "simulator.uiTree"
        case .simulatorApp: "simulator.app"
        case .simulatorText: "simulator.text"
        case .simulatorFold: "simulator.fold"
        case .simulatorFrameImage: "simulator.frameImage"
        case .simulatorEnsure: "simulator.ensure"
        case .simulatorScreenshotRead: "simulator.screenshot.read"
        case .slotsSubscribe: "slots.subscribe"
        case .slotsUnsubscribe: "slots.unsubscribe"
        case .slotsPrioritize: "slots.prioritize"
        case .slotsCancel: "slots.cancel"
        case .slotsFollow: "slots.follow"
        case .slotsUnfollow: "slots.unfollow"
        case .slotsTimelines: "slots.timelines"
        case .slotsSimulatorSamples: "slots.simulatorSamples"
        case .slotsSimulatorShutdown: "slots.simulatorShutdown"
        case .slotsSimulatorKeep: "slots.simulatorKeep"
        case .slotsSimulatorScreenshot: "slots.simulatorScreenshot"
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
        case .trustFile: "trustFile"
        case .session: "session"
        case .sessionCreated: "sessionCreated"
        case .spawnPlan: "spawnPlan"
        case .spawnPending: "spawnPending"
        case .sessionDigests: "sessionDigests"
        case .sessionSent: "sessionSent"
        case .agent: "agent"
        case .workspacePreview: "workspacePreview"
        case .branches: "branches"
        case .projectIconImage: "projectIconImage"
        case .projectIconImported: "projectIconImported"
        case .projectIconCandidates: "projectIconCandidates"
        case .worktreePool: "worktreePool"
        case .diskUsage: "diskUsage"
        case .diskReclaim: "diskReclaim"
        case .hostDirectory: "hostDirectory"
        case .linkPreview: "linkPreview"
        case .browserTab: "browserTab"
        case .simulators: "simulators"
        case .simulatorDevice: "simulatorDevice"
        case .simulatorScreenshot: "simulatorScreenshot"
        case .simulatorFrameImage: "simulatorFrameImage"
        case .simulatorRotated: "simulatorRotated"
        case .simulatorKept: "simulatorKept"
        case .simulatorServices: "simulatorServices"
        case .simulatorScreenshotChunk: "simulatorScreenshotChunk"
        case .slotSimulatorScreenshot: "slotSimulatorScreenshot"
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
        case .historySearch: "historySearch"
        case .historyRead: "historyRead"
        case .xcodes: "xcodes"
        case .taskOutput: "taskOutput"
        case .queueTaken: "queueTaken"
        case .attachmentUpload: "attachmentUpload"
        case .attachment: "attachment"
        case .attachmentData: "attachmentData"
        case .terminal: "terminal"
        case .terminalStream: "terminalStream"
        case .diffSummary: "diffSummary"
        case .diffFile: "diffFile"
        case .diffBlob: "diffBlob"
        case .fileListing: "fileListing"
        case .fileContent: "fileContent"
        case .fileSearch: "fileSearch"
        case .fileChunk: "fileChunk"
        case .editorOpened: "editorOpened"
        case .editorEdited: "editorEdited"
        case .editorSelections: "editorSelections"
        case .previewTab: "previewTab"
        case .panelTab: "panelTab"
        case .panelView: "panelView"
        case .panelActed: "panelActed"
        case .panels: "panels"
        case .panelChecked: "panelChecked"
        case .panelComparison: "panelComparison"
        case .accounts: "accounts"
        case .account: "account"
        case .accountLoginURL: "accountLoginURL"
        case .agentCompact: "agentCompact"
        case .pairing: "pairing"
        case .devices: "devices"
        case .pushTest: "pushTest"
        case .remoteStatus: "remoteStatus"
        case .remoteInterfaces: "remoteInterfaces"
        case .invitation: "invitation"
        case .hostAccess: "hostAccess"
        case .vmImage: "vmImage"
        case .providers: "providers"
        case .slotSnapshot: "slotSnapshot"
        case .slotTimeline: "slotTimeline"
        case .slotTimelines: "slotTimelines"
        case .slotSimulatorSamples: "slotSimulatorSamples"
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
        case .sessionRemoved: "session.removed"
        case .agentContext: "agent.context"
        case .accountsUpdated: "accounts"
        case .usageUpdated: "usage"
        case .modelCatalogUpdated: "modelCatalog"
        case .slashCommandsUpdated: "slashCommands"
        case .slashCommandUsageUpdated: "slashCommandUsage"
        case .providersUpdated: "providers"
        case .accountLoginNeedsCode: "account.loginNeedsCode"
        case .accountLoginResult: "account.loginResult"
        case .pairingRequested: "pairing.requested"
        case .pairingResult: "pairing.result"
        case .devicesUpdated: "devices"
        case .remoteStatusUpdated: "remote.status"
        case .invitationResult: "invitation.result"
        case .daemonStopping: "daemon.stopping"
        case .daemonDrain: "daemon.drain"
        case .hostAccessUpdated: "host.access"
        case .vmImageUpdated: "vmImage.updated"
        case .hostSettingsUpdated: "host.settings"
        case .browserTabState: "browser.tabState"
        case .browserViewer: "browser.viewer"
        case .browserApprovalRequested: "browser.approval"
        case .browserApprovalResolved: "browser.approval.resolved"
        case .layoutRevealed: "layout.revealed"
        case .heldMessageHeld: "session.messageHeld"
        case .heldMessageResolved: "session.messageHeld.resolved"
        case .personApprovalRequested: "person.approval"
        case .personApprovalResolved: "person.approval.resolved"
        case .diskLowSpace: "disk.lowSpace"
        case .simulatorHighCPU: "simulator.highCPU"
        case .diskLowSpaceState: "disk.lowSpaceState"
        case .diskUsageProgress: "disk.usageProgress"
        case .panelView: "panel.view"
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
        case .slotTimeline: "slots.timeline"
        case .filesChanged: "files"
        case .fileChanged: "file"
        case .editorOps: "editor.ops"
        case .editorState: "editor.state"
        case .editorSaved: "editor.saved"
        case .ports: "ports"
        case .simulator: "simulator"
        case .notification: "notification"
        case .browserMediaEnded: "browser.media.ended"
        case .panelRender: "panel.render"
        case .connectionNonce: "nonce"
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
        case .quickReply: "quickReply"
        case .notice: "notice"
        case .toolActivity: "toolActivity"
        case .compaction: "compaction"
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
            .quickReply(QuickReply(messageID: "m", text: "")),
            .notice(AgentNotice(level: .info, text: "")),
            .toolActivity(ToolActivity(toolUseID: "t")),
            .compaction(CompactionActivity(active: true)),
        ]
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
        84: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        85: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        86: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        87: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        88: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        89: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        90: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        91: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        92: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        93: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        94: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        95: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        96: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        97: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        98: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        99: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        100: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        101: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        102: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        103: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        104: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        105: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        106: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        107: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        108: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        109: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        110: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        111: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        112: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        113: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        114: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        115: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        116: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        117: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        118: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        119: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        120: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        121: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        122: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        123: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        124: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        125: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        126: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        127: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        128: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        129: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        130: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        131: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        132: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        133: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        134: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        135: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        136: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        137: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        138: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        139: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        140: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        141: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        142: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        143: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        144: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        145: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        146: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        147: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        148: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        149: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        150: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        151: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        152: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        153: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        154: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        155: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        156: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        157: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        158: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        159: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        160: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        161: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        162: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        163: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        164: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        165: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        166: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        167: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        168: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        169: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        170: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        171: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        172: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        173: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        174: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        175: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        176: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        177: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        178: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        179: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        180: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        181: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        182: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        183: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        184: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        185: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        186: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        187: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        188: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        189: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        190: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        191: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        192: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        193: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        194: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        195: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        196: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        197: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        198: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        199: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        200: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        201: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        202: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        203: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        204: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        205: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        206: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        207: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        208: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        209: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        210: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        211: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        212: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        213: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        214: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        215: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        216: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        217: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        218: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        219: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        220: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        221: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        222: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        223: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        224: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        225: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        226: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        227: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        228: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        229: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        230: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        231: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        232: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        233: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
        234: ["user", "assistant", "turnResult", "processExit", "notice", "unrecognized"],
    ]

    @Test func currentVersionMatchesItsPinnedConversationItems() throws {
        #expect(Self.conversationItemSurfaces[ProtocolVersion.current] == Self.allConversationItems().map(Self.conversationItemType))
        for item in Self.allConversationItems() {
            let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(item)) as? [String: Any]
            #expect(json?["type"] as? String == Self.conversationItemType(item))
        }
    }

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
        84: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        85: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        86: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        87: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        88: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        89: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        90: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        91: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        92: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        93: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        94: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        95: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        96: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        97: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        98: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        99: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        100: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        101: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        102: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        103: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        104: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        105: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        106: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        107: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        108: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        109: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        110: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        111: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        112: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        113: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        114: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        115: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        116: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        117: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        118: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        119: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        120: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        121: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval"],
        122: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        123: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        124: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        125: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        126: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        127: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        128: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        129: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        130: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        131: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        132: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        133: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        134: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        135: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        136: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        137: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        138: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        139: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        140: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        141: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        142: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        143: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        144: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        145: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        146: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        147: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        148: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        149: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        150: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        151: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        152: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        153: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        154: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        155: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        156: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        157: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        158: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed"],
        159: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff"],
        160: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff"],
        161: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff"],
        162: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        163: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        164: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        165: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        166: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        167: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        168: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        169: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        170: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        171: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        172: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        173: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        174: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        175: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        176: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        177: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        178: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        179: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        180: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        181: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        182: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        183: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        184: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        185: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        186: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        187: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        188: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        189: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        190: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        191: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        192: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        193: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        194: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        195: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        196: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        197: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        198: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        199: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        200: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        201: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        202: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        203: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        204: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        205: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        206: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        207: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        208: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        209: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        210: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        211: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        212: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        213: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        214: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        215: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        216: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        217: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        218: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        219: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        220: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        221: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        222: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        223: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        224: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        225: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        226: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        227: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        228: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        229: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        230: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        231: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        232: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        233: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
        234: ["waiting", "finished", "stopped", "limitReached", "limitReset", "terminal", "browserApproval", "reportedDone", "reportedBlocked", "reportedFailed", "reportedHandoff", "test"],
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
            .setSessionSort(.recentActivity), .createSpace(sidebarSpace, name: "s", icon: .letter, color: .blue, index: 0),
            .editSpace(sidebarSpace, name: "s", icon: .letter, color: .blue), .moveSpace(sidebarSpace, index: 0),
            .deleteSpace(sidebarSpace, into: sidebarSpace)
        ]
    }

    static func allRequests() -> [Request] {
        let target = AgentTarget(agentID: agent)
        let terminalTarget = TerminalTarget(terminalID: terminal)
        return [
            .hello(Hello(protocolVersion: 0, clientKind: .test)),
            .projectAdd(ProjectAddParams(path: "/")),
            .hostBrowse(HostBrowseParams(path: "/")),
            .projectTrust(ProjectTrustTarget(projectID: project.id)),
            .projectSetTrust(SetTrustParams(projectID: project.id, hash: nil)),
            .projectTrustFile(TrustFileParams(projectID: project.id, file: ".mcp.json")),
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: project.id, key: .tint, user: .remove)),
            .projectSetPanelSetting(SetPanelSettingParams(projectID: project.id, panel: "p", field: .every, user: .unset)),
            .projectBranches(ProjectBranchesParams(projectID: project.id)),
            .projectIconImage(ProjectIconImageParams(projectID: project.id)),
            .projectImportIcon(ImportProjectIconParams(projectID: project.id, data: Data(), ext: "png")),
            .projectIconCandidates(ProjectIconCandidatesParams(projectID: project.id)),
            .projectEmptyWorktreePool(ProjectTarget(projectID: project.id)),
            .diskUsage(DiskUsageParams(projectID: project.id)),
            .diskReclaim(DiskReclaimParams(projectID: project.id, dryRun: true)),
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
            .sessionReport(SessionReportParams(sessionID: session.id, state: .done, summary: "s")),
            .sessionSpawn(SessionSpawnParams(sessionID: session.id, prompt: "p")),
            .sessionPlan(SessionPlanParams(sessionID: session.id, summary: "s", mode: .parallel, items: [SpawnPlanDraftItem(title: "t", purpose: "p")])),
            .sessionPlanAnswer(SpawnPlanAnswerParams(sessionID: session.id, planID: "p", answer: .deny)),
            .sessionList(SessionListParams(sessionID: session.id)),
            .sessionSend(SessionSendParams(sessionID: session.id, to: session.id, text: "t")),
            .heldMessageAnswer(HeldMessageAnswerParams(messageID: "m", release: true)),
            .sessionRevokePlan(SessionTarget(sessionID: session.id)),
            .sessionDetach(SessionTarget(sessionID: session.id)),
            .sessionStop(SessionTarget(sessionID: session.id)),
            .layoutApply(LayoutApplyParams(sessionID: session.id, op: .closeTab(.diff))),
            .layoutReveal(LayoutRevealParams(sessionID: session.id, surface: .diff)),
            .sessionMarkSeen(SessionSeenParams(sessionID: session.id)),
            .sessionRunSetup(SessionTarget(sessionID: session.id)),
            .sessionVisible(SessionVisibleParams(sessionIDs: [session.id])),
            .browserOpen(BrowserOpenParams(sessionID: session.id, url: "")),
            .browserSetAppearance(BrowserSetAppearanceParams(tabID: browserTab, appearance: .dark)),
            .agentPrompt(AgentPromptParams(agentID: agent, text: "")),
            .agentInterrupt(target),
            .agentRespond(AgentRespondParams(agentID: agent, requestID: "r", decision: .allow)),
            .agentSubscribe(target),
            .agentUnsubscribe(target),
            .agentHistory(AgentHistoryParams(agentID: agent, before: 0, limit: nil)),
            .historySearch(HistorySearchParams(query: "q")),
            .historyRead(HistoryReadParams()),
            .agentClear(target),
            .agentCreate(AgentCreateParams(sessionID: SessionID(host: agent.host, local: "s"), prompt: "p")),
            .agentClose(AgentCloseParams(agentID: agent)),
            .agentReopen(target),
            .agentRename(AgentRenameParams(agentID: agent, name: "n")),
            .agentSetProvider(AgentSetProviderParams(agentID: agent, provider: .codex)),
            .agentCompact(AgentCompactParams(agentID: agent, focus: nil, minTokens: nil)),
            .agentQueueSendNow(QueuedPromptTarget(agentID: agent, id: "q")),
            .agentQueueCancel(QueuedPromptTarget(agentID: agent, id: "q")),
            .agentQueueTake(QueuedPromptTarget(agentID: agent, id: "q")),
            .attachmentBegin(AttachmentBeginParams(agentID: agent, name: "a", mimeType: "text/plain", size: 0)),
            .attachmentFinish(AttachmentUploadTarget(uploadID: 1)),
            .attachmentCancel(AttachmentUploadTarget(uploadID: 1)),
            .attachmentRead(AttachmentReadParams(agentID: agent, id: AttachmentID(hashing: Data()))),
            .attachmentDerive(AttachmentDeriveParams(agentID: agent, id: AttachmentID(hashing: Data()), imageSize: .medium)),
            .attachmentMovePending(AttachmentMovePendingParams(agentID: agent, fromProjectID: project.id, toProjectID: project.id)),
            .attachmentDiscardPending(AttachmentDiscardPendingParams(projectID: project.id, agentID: agent)),
            .taskOutput(TaskOutputParams(agentID: agent, taskID: "t", offset: nil)),
            .taskStop(TaskStopParams(agentID: agent, taskID: "t")),
            .terminalOpen(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24)),
            .terminalClose(terminalTarget),
            .terminalRestart(TerminalRestartParams(terminalID: terminal, cols: 80, rows: 24)),
            .terminalResize(TerminalResizeParams(terminalID: terminal, cols: 80, rows: 24)),
            .terminalTheme(TerminalThemeParams(sessionID: session.id, scheme: .dark, foreground: "#FFFFFF", background: "#000000")),
            .terminalSubscribe(TerminalSubscribeParams(terminalID: terminal, streamID: 1)),
            .terminalUnsubscribe(terminalTarget),
            .diffSubscribe(DiffSubscribeParams(sessionID: session.id)),
            .diffUnsubscribe(DiffSubscribeParams(sessionID: session.id)),
            .diffFile(DiffFileParams(sessionID: session.id, path: "a")),
            .diffBlob(DiffBlobParams(sessionID: session.id, path: "a", side: .base)),
            .diffCommit(DiffCommitParams(sessionID: session.id, sha: String(repeating: "a", count: 40))),
            .filesList(FilePathParams(sessionID: session.id, path: "")),
            .filesRead(FilePathParams(sessionID: session.id, path: "a")),
            .filesSearch(FileSearchParams(sessionID: session.id, query: "a")),
            .filesSubscribe(SessionTarget(sessionID: session.id)),
            .filesUnsubscribe(SessionTarget(sessionID: session.id)),
            .filesReadRange(FileRangeParams(sessionID: session.id, path: "a", offset: 0, length: 1)),
            .filesWatch(FilePathParams(sessionID: session.id, path: "a")),
            .filesUnwatch(FilePathParams(sessionID: session.id, path: "a")),
            .editorOpen(EditorOpenParams(sessionID: session.id, path: "a")),
            .editorEdit(EditorEditParams(sessionID: session.id, bufferID: "b", epoch: "e", baseRevision: 0, ops: [])),
            .editorClose(EditorBufferTarget(sessionID: session.id, bufferID: "b")),
            .editorSaveCopy(EditorSaveCopyParams(sessionID: session.id, bufferID: "b", path: "c")),
            .editorSelect(EditorSelectParams(sessionID: session.id, bufferID: "b", epoch: "e", revision: 1, location: 0, length: 0)),
            .editorSelection(SessionTarget(sessionID: session.id)),
            .previewOpen(PreviewOpenParams(sessionID: session.id, path: "a")),
            .panelOpen(PanelOpenParams(sessionID: session.id, panel: "p")),
            .panelSetState(PanelSetStateParams(sessionID: session.id, tabID: PanelTabID(host: session.id.host, local: "pn"), state: [:])),
            .panelAct(PanelActParams(sessionID: session.id, tabID: PanelTabID(host: session.id.host, local: "pn"), input: .detail(row: "r"))),
            .panelView(PanelTabTarget(sessionID: session.id, tabID: PanelTabID(host: session.id.host, local: "pn"))),
            .panelTrust(PanelTrustParams(sessionID: session.id, panel: "p", hash: "h")),
            .panelRefresh(PanelTabTarget(sessionID: session.id, tabID: PanelTabID(host: session.id.host, local: "pn"))),
            .panelList(PanelListParams(sessionID: session.id)),
            .panelCatalog(PanelCatalogParams(projectID: ProjectID(host: session.id.host, local: "p"))),
            .panelCustomize(PanelBundledParams(panel: "p")),
            .panelCompare(PanelBundledParams(panel: "p")),
            .panelKeepCustomized(PanelKeepCustomizedParams(panel: "p", version: "v")),
            .panelResetToBundled(PanelBundledParams(panel: "p")),
            .panelCheck(PanelCheckParams(sessionID: session.id, panel: "p")),
            .panelRenderAnswer(PanelRenderAnswerParams(token: "t")),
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
            .projectSetPlanApproval(ProjectPlanApprovalParams(projectID: project.id, value: .allow)),
            .projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: project.id, allowed: false)),
            .accountSetDefault(SetDefaultAccountParams(accountID: nil)),
            .usageRefresh(AccountTarget(accountID: "a")),
            .slashCommandUsed(SlashCommandUsedParams(provider: .claude, name: "a")),
            .agentSetSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings())),
            .pairingApprove(id: "p"),
            .pairingDeny(id: "p"),
            .deviceList,
            .deviceRevoke(id: "d-00000000"),
            .pushRegister(PushRegisterParams(relay: PushRelay.defaultOrigin, id: "r", key: "k", kinds: [.waiting], muted: true)), .pushUnregister,
            .pushTest(PushTestParams(deviceID: "d-00000000")),
            .remoteStatus,
            .remoteConfigure(RemoteConfigureParams(enabled: true)), .remoteInterfaces,
            .invitationCreate, .invitationCancel(id: "i"),
            .daemonShutdown(DaemonShutdownParams(restart: true)),
            .daemonCancelDrain,
            .hostCheckAccess, .vmImageStatus, .vmImageSetup(VMImageSetupParams(xcode: "27.2", source: "r:27", update: true)), .vmImageCancel, .vmImageDelete(VMImageDeleteParams(build: "27A1")),
            .projectSetXcode(ProjectXcodeParams(projectID: project.id, xcode: "27.2")),
            .sessionSetXcode(SessionXcodeParams(sessionID: session.id, xcode: nil)), .xcodeList,
            .providersCheck,
            .hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(false))),
            .hostSetUserShims(HostUserShimsParams(installed: true)),
            .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.waiting], viewing: [session.id])),
            .clientActivity(ClientActivityParams(state: .idle, idleSeconds: 30, notificationsAllowed: true)),
            .slotsSubscribe, .slotsUnsubscribe,
            .slotsPrioritize(SlotPrioritizeParams(sessionID: SlotsWireTests.session, minutes: 30)),
            .slotsCancel(SlotCancelParams(jobID: "build:1")),
            .slotsFollow(SlotFollowParams(jobID: "build:1")), .slotsUnfollow(SlotFollowParams(jobID: "build:1")), .slotsTimelines,
            .slotsSimulatorSamples(SlotSimulatorParams(udid: "U")), .slotsSimulatorShutdown(SlotSimulatorParams(udid: "U")),
            .slotsSimulatorKeep(SlotSimulatorKeepParams(udid: "U", minutes: 30)),
            .slotsSimulatorScreenshot(SlotSimulatorParams(udid: "U")),
            .sub(.session(session.id)),
            .unsub(.session(session.id)),
            .simulatorList(SessionTarget(sessionID: session.id)),
            .simulatorBoot(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorShutdown(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorAttach(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorDetach(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorControl(SimulatorControlParams(sessionID: session.id, udid: "U", setting: .appearance, value: "dark")),
            .simulatorInput(SimulatorInputParams(sessionID: session.id, udid: "U", seq: 1, events: [])),
            .simulatorPointer(SimulatorPointerParams(sessionID: session.id, udid: "U", events: [.begin])),
            .simulatorScreenshot(SimulatorScreenshotParams(sessionID: session.id, udid: "U", attachTo: nil)),
            .simulatorSubscribe(SessionTarget(sessionID: session.id)),
            .simulatorUnsubscribe(SessionTarget(sessionID: session.id)),
            .simulatorRecover(SimulatorDeviceParams(sessionID: session.id, udid: "U")),
            .simulatorButton(SimulatorButtonParams(sessionID: session.id, udid: "U", button: .home)),
            .simulatorRotate(SimulatorRotateParams(sessionID: session.id, udid: "U")),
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
            .simulatorEnsure(SimulatorEnsureParams(sessionID: session.id, type: "iPhone 17")),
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
            .browserInspectorOpen(BrowserTabTarget(tabID: browserTab)),
            .browserInspectorClose(BrowserTabTarget(tabID: browserTab)),
            .personApprovalAnswer(PersonApprovalAnswerParams(id: "r", allow: true)),
            .simulatorKeep(SimulatorKeepParams(sessionID: session.id, udid: "U", minutes: 30)),
            .simulatorServices(SimulatorServicesParams(sessionID: session.id, set: ["x": true], unset: ["y"])),
            .projectSimulatorServices(ProjectSimulatorServicesParams(projectID: project.id, set: ["x": true], unset: ["y"])),
            .projectSettings(ProjectSettingsParams(sessionID: session.id, changes: [.setupWait: .set(.bool(true))], shared: true)),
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
            .trustFile(TrustFile(file: ".mcp.json", current: .absent, approved: nil)),
            .session(session),
            .sessionCreated(SessionCreated(session: session, promptError: nil)),
            .spawnPlan(SpawnPlanWireTests.plan),
            .spawnPending(SpawnPending(planID: "p", itemID: "i")),
            .sessionDigests(SessionDigests(sessions: [])),
            .sessionSent(SessionSent(status: .held, reason: "r")),
            .agent(Agent(id: agent, conversationID: nil, previousConversationIDs: [])),
            .workspacePreview(WorkspacePreview(kind: .worktree, branch: "b", directoryName: "d")),
            .branches(ProjectBranches(branches: [BranchInfo(name: "main")], defaultBase: "HEAD")),
            .projectIconImage(ProjectIconImage(data: Data(), type: "png", token: "t")),
            .projectIconImported(ImportProjectIconResult(path: "icon.png")),
            .projectIconCandidates(ProjectIconCandidates(candidates: [IconCandidate(path: "a.png", kind: .file, token: "t")])),
            .worktreePool(WorktreePoolCounts(free: 1, held: 2)),
            .diskUsage(DiskWireTests.usage),
            .diskReclaim(DiskWireTests.reclaim),
            .hostDirectory(HostDirectory(path: "/", home: "/", parent: nil, entries: [], places: [], projectFolders: [])),
            .linkPreview(LinkPreview(url: "https://example.com", kind: .generic, title: "t", fetchedAt: Date(timeIntervalSince1970: 0))),
            .browserTab(browserTab),
            .simulators([SimulatorDevice(udid: "U", name: "n", runtime: "r", state: .booted, isAvailable: true)]),
            .simulatorDevice(SimulatorDevice(udid: "U", name: "n", runtime: "r", state: .shutdown, isAvailable: true, ownedBySession: true)),
            .simulatorScreenshot(SimulatorScreenshot(png: Data([1]), attachmentID: nil)),
            .simulatorAttached(SimulatorAttached(udid: "U", streamID: SimulatorWire.streamFlag | 1, width: 1, height: 2, orientationDegrees: 0, ringName: nil)),
            .simulatorTab(simulatorTab),
            .simulatorUITree(SimulatorUITree(width: 1, height: 2, elements: [])),
            .simulatorFrameImage(SimulatorFrameImage(png: Data([1]))),
            .simulatorRotated(SimulatorRotated(orientation: .landscapeLeft, displayDegrees: 270)),
            .simulatorKept(SimulatorKept(devices: [SimulatorKept.Device(udid: "U", keptUntil: Date(timeIntervalSince1970: 0))])),
            .simulatorServices(SimulatorServicesState(services: [.init(id: "x", name: "X", effect: "e", running: true, source: .builtIn)])),
            .simulatorScreenshotChunk(SimulatorScreenshotChunk(data: Data([1]), total: 1)),
            .slotSimulatorScreenshot(SlotSimulatorScreenshot(jpeg: Data([1]))),
            .browserViewport(BrowserViewport(w: 800, h: 600, scale: 2)),
            .browserMedia(BrowserMediaAttached(streamID: SimulatorWire.streamFlag | 1, epoch: 1)),
            .browserSelection(BrowserSelection(text: "")),
            .browserCdp(BrowserCdpResult(result: .object([:]))),
            .browserSiteGrants(BrowserSiteGrantList(grants: [BrowserSiteGrant(site: "example.com", decision: .allow)], persisted: true)),
            .accepted,
            .conversation(ConversationSnapshot(agentID: agent, conversation: Conversation(), seq: 0)),
            .history(AgentHistoryPage(agentID: agent, firstIndex: 0, items: [], toolResults: [:], hasMore: false)),
            .historySearch(HistorySearchResults(hits: [])),
            .historyRead(HistoryReadPage(agentID: agent, sessionID: session.id, conversationID: "c", current: true, total: 0, entries: [])),
            .xcodes(XcodeList(xcodes: [XcodeInstall(path: "/Applications/Xcode.app", version: "27.2", build: "27C5050")])),
            .taskOutput(TaskOutput(text: "", nextOffset: 0, running: false, truncated: false)),
            .queueTaken(QueueTaken(text: "")),
            .attachmentUpload(AttachmentUpload(uploadID: 1)),
            .attachment(AttachmentInfo(id: AttachmentID(hashing: Data()), name: "a", kind: .file, mimeType: "text/plain", size: 0)),
            .attachmentData(AttachmentData(info: AttachmentInfo(id: AttachmentID(hashing: Data()), name: "a", kind: .file, mimeType: "text/plain", size: 0), data: Data())),
            .terminal(info),
            .terminalStream(TerminalSubscription(terminalID: terminal, streamID: 1, replayStart: 0, replayEnd: 0, cols: 80, rows: 24, info: info)),
            .diffSummary(DiffSummary(sessionID: session.id, revision: 0, base: nil, files: [], truncated: false)),
            .diffFile(DiffFile(sessionID: session.id, path: "a", hash: "h", isBinary: false, tooLarge: false, hunks: [])),
            .diffBlob(DiffBlob(sessionID: session.id, path: "a", side: .current, size: 0, data: Data())),
            .fileListing(FileListing(entries: [])), .fileContent(.binary(size: 0)), .fileSearch(FileSearchResult(paths: [], truncated: false)),
            .fileChunk(FileChunk(data: Data(), total: 0, version: "v")),
            .editorOpened(EditorOpened(editable: false, reason: .binary, buffer: nil)),
            .editorEdited(EditorEdited(revision: 1)),
            .editorSelections(EditorSelections(selections: [])),
            .previewTab(PreviewTab(id: PreviewTabID(host: session.id.host, local: "p"), path: "a")),
            .panelTab(PanelTab(id: PanelTabID(host: session.id.host, local: "pn"), panel: "p")),
            .panelView(PanelView(sessionID: session.id, tabID: PanelTabID(host: session.id.host, local: "pn"))),
            .panelActed(PanelActed(effect: .show(session.id))),
            .panels([PanelInfo(name: "p", source: .host, folder: "/p")]),
            .panelChecked(PanelCheckResult()),
            .panelComparison(PanelComparison(panel: "p", version: "v", files: [])),
            .accounts([]),
            .account(Account(id: "default", label: "Default", createdAt: Date(timeIntervalSince1970: 0))),
            .accountLoginURL("https://claude.ai/oauth/authorize"),
            .agentCompact(AgentCompactResult(queued: true, contextTokens: 1, skipped: nil)),
            .pairing(PairingInfo(id: "p", code: "123456", deviceName: nil, expiresAt: Date(timeIntervalSince1970: 0))),
            .devices([]), .pushTest([PushTestResult(deviceID: "d-00000000", outcome: .ok)]),
            .remoteStatus(RemoteStatus(enabled: false, listening: [], failure: nil, connections: 0)),
            .remoteInterfaces([RemoteInterface(name: "en0", address: "192.168.1.5", label: "Wi-Fi", kind: .wifi)]),
            .invitation(Invitation(id: "i", link: "percolator://pair", urls: [], hostKey: "k", expiresAt: Date(timeIntervalSince1970: 0))),
            .hostAccess(HostAccess(fullDiskAccess: false)), .vmImage(VMImageState()),
            .providers([ProviderInfo(id: .claude, displayName: "Claude", available: true)]),
            .slotSnapshot(SlotsWireTests.snapshot),
            .slotTimeline(SlotTimelineWireTests.snapshot),
            .slotTimelines([SlotTimelineWireTests.summary]),
            .slotSimulatorSamples([]),
            .failure(ProtocolError(code: .internalError, message: "")),
        ]
    }

    static func allEvents() -> [Event] {
        [
            .projectUpserted(project), .projectRemoved(ProjectRemoved(projectID: project.id)), .sidebar(SidebarLayout(entries: [.project(project.id)])), .accountsDefault(DefaultAccount(accountID: nil)),
            .sessionUpserted(session), .sessionRemoved(SessionRemoved(sessionID: session.id, projectID: project.id)),
            .agentContext(AgentContext(sessionID: session.id, agentID: AgentID(host: session.id.host, local: "a"), context: ContextUsage(usedTokens: 1))),
            .accountsUpdated([]),
            .usageUpdated([:]), .modelCatalogUpdated(provider: .claude, models: []), .slashCommandsUpdated(provider: .claude, names: []), .slashCommandUsageUpdated(provider: .claude, usage: [:]),
            .providersUpdated([]),
            .accountLoginNeedsCode(AccountTarget(accountID: "a")), .accountLoginResult(AccountLoginResult(accountID: "a", ok: true)),
            .pairingRequested(PairingInfo(id: "p", code: "123456", deviceName: "iPhone", expiresAt: Date(timeIntervalSince1970: 0))),
            .pairingResult(PairingResult(id: "p", outcome: .approved)), .devicesUpdated([]),
            .invitationResult(InvitationResult(id: "i", outcome: .paired)), .remoteStatusUpdated(RemoteStatus(enabled: false, listening: [], connections: 0)),
            .hostAccessUpdated(HostAccess(fullDiskAccess: true)), .vmImageUpdated(VMImageState()), .daemonStopping(DaemonStopping(restart: false)),
            .daemonDrain(DaemonDrainEvent(drain: DaemonDrain(action: .quit, blockers: []))),
            .hostSettingsUpdated(HostSettingsWireTests.sample),
            .browserTabState(BrowserTabState(sessionID: session.id, tab: BrowserTab(id: browserTab, url: ""))),
            .browserViewer(BrowserViewerEvent(sessionID: session.id, tabID: browserTab, kind: .cursor(2))),
            .browserApprovalRequested(BrowserApprovalRequest(id: "r", sessionID: session.id, tabID: browserTab, project: "/p", site: "example.com", url: "https://example.com/", firstGrant: true)),
            .browserApprovalResolved("r"),
            .layoutRevealed(LayoutRevealParams(sessionID: session.id, surface: .diff)),
            .heldMessageHeld(HeldSessionMessage(id: "m", from: session.id, fromName: "a", to: session.id, toName: "b", excerpt: "e", reason: "r")),
            .heldMessageResolved("m"),
            .personApprovalRequested(PersonApprovalRequest(id: "r", summary: "s", origin: "o", provenance: "p", expiresAt: Date(timeIntervalSince1970: 0))),
            .personApprovalResolved("r"),
            .diskLowSpace(DiskLowSpaceWireTests.report), .diskLowSpaceState(DiskLowSpaceStateWireTests.state),
            .diskUsageProgress(DiskUsageProgress(projectID: project.id, done: 1, total: 2)),
            .panelView(PanelView(sessionID: session.id, tabID: PanelTabID(host: session.id.host, local: "pn"))),
            .simulatorHighCPU(SimulatorHighCPUWireTests.report),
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
            .slotTimeline(SlotTimelineWireTests.delta),
            .filesChanged(FilesChanged(sessionID: session.id, dirs: [""])),
            .fileChanged(FileChanged(sessionID: session.id, path: "a", change: .modified)),
            .editorOps(EditorOps(sessionID: session.id, bufferID: "b", epoch: "e", revision: 1, ops: [], author: .disk)),
            .editorState(EditorState(sessionID: session.id, bufferID: "b", epoch: "e", editable: true)),
            .editorSaved(EditorSaved(sessionID: session.id, bufferID: "b", epoch: "e", revision: 1)),
            .ports(PortsSnapshot(sessionID: session.id, servers: [])),
            .simulator(SimulatorState(sessionID: session.id, devices: [], attached: [])),
            .notification(NotificationsWireTests.sample),
            .browserMediaEnded(BrowserMediaEnded(tabID: browserTab, streamID: SimulatorWire.streamFlag | 1, reason: .detached)),
            .panelRender(PanelRender(token: "t", tree: PanelTree(body: .unknown(kind: "k", raw: .null)), width: 1, height: 1, appearance: .light)),
            .connectionNonce(ConnectionNonce(nonce: String(repeating: "a", count: PersonTicket.hexLength))),
        ]
    }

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
        84: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        85: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        86: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        87: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator"],
        88: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        89: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        90: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        91: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        92: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        93: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        94: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        95: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        96: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        97: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        98: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        99: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        100: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        101: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        102: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        103: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        104: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        105: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        106: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        107: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        108: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        109: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        110: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        111: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        112: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        113: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        114: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        115: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        116: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        117: ["agent", "diff", "terminal", "tasks", "settings", "home", "files", "browser", "simulator", "preview"],
        // 118: `home` retired (#893); an older peer's Home tab decodes as `.unknown`.
        118: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        119: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        120: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        121: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        122: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        123: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        124: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        125: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        126: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        127: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        128: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        129: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        130: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        131: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        132: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        133: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        134: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        135: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        136: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        137: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        138: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        139: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        140: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        141: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        142: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        143: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        144: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        145: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        146: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        147: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        148: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        149: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        150: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        151: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        152: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        153: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        154: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        155: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        156: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        157: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        158: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        159: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        160: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        161: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        162: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        163: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        164: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        165: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        166: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        167: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        168: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        169: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        170: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        171: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        172: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        173: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        174: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        175: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        176: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        177: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        178: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        179: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        180: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        181: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        182: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        183: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        184: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        185: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        186: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        187: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        188: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        189: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        190: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        191: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        192: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        193: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        194: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        195: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        196: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        197: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        198: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        199: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        200: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        201: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview"],
        202: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        203: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        204: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        205: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        206: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        207: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        208: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        209: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        210: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        211: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        212: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        213: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        214: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        215: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        216: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        217: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        218: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        219: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        220: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        221: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        222: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        223: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        224: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        225: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        226: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        227: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        228: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        229: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        230: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        231: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        232: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        233: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
        234: ["agent", "diff", "terminal", "tasks", "settings", "files", "browser", "simulator", "preview", "panel"],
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
        84: [64, 96, 96],
        85: [64, 96, 96],
        86: [64, 96, 96],
        87: [64, 96, 96],
        88: [64, 96, 96],
        89: [64, 96, 96],
        90: [64, 96, 96],
        91: [64, 96, 96],
        92: [64, 96, 96],
        93: [64, 96, 96],
        94: [64, 96, 96],
        95: [64, 96, 96],
        96: [64, 96, 96],
        97: [64, 96, 96],
        98: [64, 96, 96],
        99: [64, 96, 96],
        100: [64, 96, 96],
        101: [64, 96, 96],
        102: [64, 96, 96],
        103: [64, 96, 96],
        104: [64, 96, 96],
        105: [64, 96, 96],
        106: [64, 96, 96],
        107: [64, 96, 96],
        108: [64, 96, 96],
        109: [64, 96, 96],
        110: [64, 96, 96],
        111: [64, 96, 96],
        112: [64, 96, 96],
        113: [64, 96, 96],
        114: [64, 96, 96],
        115: [64, 96, 96],
        116: [64, 96, 96],
        117: [64, 96, 96],
        118: [64, 96, 96],
        119: [64, 96, 96],
        120: [64, 96, 96],
        121: [64, 96, 96],
        122: [64, 96, 96],
        123: [64, 96, 96],
        124: [64, 96, 96],
        125: [64, 96, 96],
        126: [64, 96, 96],
        127: [64, 96, 96],
        128: [64, 96, 96],
        129: [64, 96, 96],
        130: [64, 96, 96],
        131: [64, 96, 96],
        132: [64, 96, 96],
        133: [64, 96, 96],
        134: [64, 96, 96],
        135: [64, 96, 96],
        136: [64, 96, 96],
        137: [64, 96, 96],
        138: [64, 96, 96],
        139: [64, 96, 96],
        140: [64, 96, 96],
        141: [64, 96, 96],
        142: [64, 96, 96],
        143: [64, 96, 96],
        144: [64, 96, 96],
        145: [64, 96, 96],
        146: [64, 96, 96],
        147: [64, 96, 96],
        148: [64, 96, 96],
        149: [64, 96, 96],
        150: [64, 96, 96],
        151: [64, 96, 96],
        152: [64, 96, 96],
        153: [64, 96, 96],
        154: [64, 96, 96],
        155: [64, 96, 96],
        156: [64, 96, 96],
        157: [64, 96, 96],
        158: [64, 96, 96],
        159: [64, 96, 96],
        160: [64, 96, 96],
        161: [64, 96, 96],
        162: [64, 96, 96],
        163: [64, 96, 96],
        164: [64, 96, 96],
        165: [64, 96, 96],
        166: [64, 96, 96],
        167: [64, 96, 96],
        168: [64, 96, 96],
        169: [64, 96, 96],
        170: [64, 96, 96],
        171: [64, 96, 96],
        172: [64, 96, 96],
        173: [64, 96, 96],
        174: [64, 96, 96],
        175: [64, 96, 96],
        176: [64, 96, 96],
        177: [64, 96, 96],
        178: [64, 96, 96],
        179: [64, 96, 96],
        180: [64, 96, 96],
        181: [64, 96, 96],
        182: [64, 96, 96],
        183: [64, 96, 96],
        184: [64, 96, 96],
        185: [64, 96, 96],
        186: [64, 96, 96],
        187: [64, 96, 96],
        188: [64, 96, 96],
        189: [64, 96, 96],
        190: [64, 96, 96],
        191: [64, 96, 96],
        192: [64, 96, 96],
        193: [64, 96, 96],
        194: [64, 96, 96],
        195: [64, 96, 96],
        196: [64, 96, 96],
        197: [64, 96, 96],
        198: [64, 96, 96],
        199: [64, 96, 96],
        200: [64, 96, 96],
        201: [64, 96, 96],
        202: [64, 96, 96],
        203: [64, 96, 96],
        204: [64, 96, 96],
        205: [64, 96, 96],
        206: [64, 96, 96],
        207: [64, 96, 96],
        208: [64, 96, 96],
        209: [64, 96, 96],
        210: [64, 96, 96],
        211: [64, 96, 96],
        212: [64, 96, 96],
        213: [64, 96, 96],
        214: [64, 96, 96],
        215: [64, 96, 96],
        216: [64, 96, 96],
        217: [64, 96, 96],
        218: [64, 96, 96],
        219: [64, 96, 96],
        220: [64, 96, 96],
        221: [64, 96, 96],
        222: [64, 96, 96],
        223: [64, 96, 96],
        224: [64, 96, 96],
        225: [64, 96, 96],
        226: [64, 96, 96],
        227: [64, 96, 96],
        228: [64, 96, 96],
        229: [64, 96, 96],
        230: [64, 96, 96],
        231: [64, 96, 96],
        232: [64, 96, 96],
        233: [64, 96, 96],
        234: [64, 96, 96],
    ]
}

extension WireSurfaceTests {
    static func allSurfaces() -> [Surface] {
        [.agent(agent), .diff, .terminal(terminal), .tasks(agent), .settings, .files, .browser(browserTab), .simulator(simulatorTab), .preview(PreviewTabID(host: agent.host, local: "p")), .panel(PanelTabID(host: agent.host, local: "pn"))]
    }

    static func surfaceKind(_ surface: Surface) -> String {
        switch surface {
        case .agent: "agent"
        case .diff: "diff"
        case .terminal: "terminal"
        case .tasks: "tasks"
        case .settings: "settings"
        case .files: "files"
        case .browser: "browser"
        case .simulator: "simulator"
        case .preview: "preview"
        case .panel: "panel"
        case .unknown(let kind, _, _): kind
        }
    }
}


extension WireSurfaceTests {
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
        84: ["mac", "ios", "cli", "test", "tool"],
        85: ["mac", "ios", "cli", "test", "tool"],
        86: ["mac", "ios", "cli", "test", "tool"],
        87: ["mac", "ios", "cli", "test", "tool"],
        88: ["mac", "ios", "cli", "test", "tool"],
        89: ["mac", "ios", "cli", "test", "tool"],
        90: ["mac", "ios", "cli", "test", "tool"],
        91: ["mac", "ios", "cli", "test", "tool"],
        92: ["mac", "ios", "cli", "test", "tool"],
        93: ["mac", "ios", "cli", "test", "tool"],
        94: ["mac", "ios", "cli", "test", "tool"],
        95: ["mac", "ios", "cli", "test", "tool"],
        96: ["mac", "ios", "cli", "test", "tool"],
        97: ["mac", "ios", "cli", "test", "tool"],
        98: ["mac", "ios", "cli", "test", "tool"],
        99: ["mac", "ios", "cli", "test", "tool"],
        100: ["mac", "ios", "cli", "test", "tool"],
        101: ["mac", "ios", "cli", "test", "tool"],
        102: ["mac", "ios", "cli", "test", "tool"],
        103: ["mac", "ios", "cli", "test", "tool"],
        104: ["mac", "ios", "cli", "test", "tool"],
        105: ["mac", "ios", "cli", "test", "tool"],
        106: ["mac", "ios", "cli", "test", "tool"],
        107: ["mac", "ios", "cli", "test", "tool"],
        108: ["mac", "ios", "cli", "test", "tool"],
        109: ["mac", "ios", "cli", "test", "tool"],
        110: ["mac", "ios", "cli", "test", "tool"],
        111: ["mac", "ios", "cli", "test", "tool"],
        112: ["mac", "ios", "cli", "test", "tool"],
        113: ["mac", "ios", "cli", "test", "tool"],
        114: ["mac", "ios", "cli", "test", "tool"],
        115: ["mac", "ios", "cli", "test", "tool"],
        116: ["mac", "ios", "cli", "test", "tool"],
        117: ["mac", "ios", "cli", "test", "tool"],
        118: ["mac", "ios", "cli", "test", "tool"],
        119: ["mac", "ios", "cli", "test", "tool"],
        120: ["mac", "ios", "cli", "test", "tool"],
        121: ["mac", "ios", "cli", "test", "tool"],
        122: ["mac", "ios", "cli", "test", "tool"],
        123: ["mac", "ios", "cli", "test", "tool"],
        124: ["mac", "ios", "cli", "test", "tool"],
        125: ["mac", "ios", "cli", "test", "tool"],
        126: ["mac", "ios", "cli", "test", "tool"],
        127: ["mac", "ios", "cli", "test", "tool"],
        128: ["mac", "ios", "cli", "test", "tool"],
        129: ["mac", "ios", "cli", "test", "tool"],
        130: ["mac", "ios", "cli", "test", "tool"],
        131: ["mac", "ios", "cli", "test", "tool"],
        132: ["mac", "ios", "cli", "test", "tool"],
        133: ["mac", "ios", "cli", "test", "tool"],
        134: ["mac", "ios", "cli", "test", "tool"],
        135: ["mac", "ios", "cli", "test", "tool"],
        136: ["mac", "ios", "cli", "test", "tool"],
        137: ["mac", "ios", "cli", "test", "tool"],
        138: ["mac", "ios", "cli", "test", "tool"],
        139: ["mac", "ios", "cli", "test", "tool"],
        140: ["mac", "ios", "cli", "test", "tool"],
        141: ["mac", "ios", "cli", "test", "tool"],
        142: ["mac", "ios", "cli", "test", "tool"],
        143: ["mac", "ios", "cli", "test", "tool"],
        144: ["mac", "ios", "cli", "test", "tool"],
        145: ["mac", "ios", "cli", "test", "tool"],
        146: ["mac", "ios", "cli", "test", "tool"],
        147: ["mac", "ios", "cli", "test", "tool"],
        148: ["mac", "ios", "cli", "test", "tool"],
        149: ["mac", "ios", "cli", "test", "tool"],
        150: ["mac", "ios", "cli", "test", "tool"],
        151: ["mac", "ios", "cli", "test", "tool"],
        152: ["mac", "ios", "cli", "test", "tool"],
        153: ["mac", "ios", "cli", "test", "tool"],
        154: ["mac", "ios", "cli", "test", "tool"],
        155: ["mac", "ios", "cli", "test", "tool"],
        156: ["mac", "ios", "cli", "test", "tool"],
        157: ["mac", "ios", "cli", "test", "tool"],
        158: ["mac", "ios", "cli", "test", "tool"],
        159: ["mac", "ios", "cli", "test", "tool"],
        160: ["mac", "ios", "cli", "test", "tool"],
        161: ["mac", "ios", "cli", "test", "tool"],
        162: ["mac", "ios", "cli", "test", "tool"],
        163: ["mac", "ios", "cli", "test", "tool"],
        164: ["mac", "ios", "cli", "test", "tool"],
        165: ["mac", "ios", "cli", "test", "tool"],
        166: ["mac", "ios", "cli", "test", "tool"],
        167: ["mac", "ios", "cli", "test", "tool"],
        168: ["mac", "ios", "cli", "test", "tool"],
        169: ["mac", "ios", "cli", "test", "tool"],
        170: ["mac", "ios", "cli", "test", "tool"],
        171: ["mac", "ios", "cli", "test", "tool"],
        172: ["mac", "ios", "cli", "test", "tool"],
        173: ["mac", "ios", "cli", "test", "tool"],
        174: ["mac", "ios", "cli", "test", "tool"],
        175: ["mac", "ios", "cli", "test", "tool"],
        176: ["mac", "ios", "cli", "test", "tool"],
        177: ["mac", "ios", "cli", "test", "tool"],
        178: ["mac", "ios", "cli", "test", "tool"],
        179: ["mac", "ios", "cli", "test", "tool"],
        180: ["mac", "ios", "cli", "test", "tool"],
        181: ["mac", "ios", "cli", "test", "tool"],
        182: ["mac", "ios", "cli", "test", "tool"],
        183: ["mac", "ios", "cli", "test", "tool"],
        184: ["mac", "ios", "cli", "test", "tool"],
        185: ["mac", "ios", "cli", "test", "tool"],
        186: ["mac", "ios", "cli", "test", "tool"],
        187: ["mac", "ios", "cli", "test", "tool"],
        188: ["mac", "ios", "cli", "test", "tool"],
        189: ["mac", "ios", "cli", "test", "tool"],
        190: ["mac", "ios", "cli", "test", "tool"],
        191: ["mac", "ios", "cli", "test", "tool"],
        192: ["mac", "ios", "cli", "test", "tool"],
        193: ["mac", "ios", "cli", "test", "tool"],
        194: ["mac", "ios", "cli", "test", "tool"],
        195: ["mac", "ios", "cli", "test", "tool"],
        196: ["mac", "ios", "cli", "test", "tool"],
        197: ["mac", "ios", "cli", "test", "tool"],
        198: ["mac", "ios", "cli", "test", "tool"],
        199: ["mac", "ios", "cli", "test", "tool"],
        200: ["mac", "ios", "cli", "test", "tool"],
        201: ["mac", "ios", "cli", "test", "tool"],
        202: ["mac", "ios", "cli", "test", "tool"],
        203: ["mac", "ios", "cli", "test", "tool"],
        204: ["mac", "ios", "cli", "test", "tool"],
        205: ["mac", "ios", "cli", "test", "tool"],
        206: ["mac", "ios", "cli", "test", "tool"],
        207: ["mac", "ios", "cli", "test", "tool"],
        208: ["mac", "ios", "cli", "test", "tool"],
        209: ["mac", "ios", "cli", "test", "tool"],
        210: ["mac", "ios", "cli", "test", "tool"],
        211: ["mac", "ios", "cli", "test", "tool"],
        212: ["mac", "ios", "cli", "test", "tool"],
        213: ["mac", "ios", "cli", "test", "tool"],
        214: ["mac", "ios", "cli", "test", "tool"],
        215: ["mac", "ios", "cli", "test", "tool"],
        216: ["mac", "ios", "cli", "test", "tool"],
        217: ["mac", "ios", "cli", "test", "tool"],
        218: ["mac", "ios", "cli", "test", "tool"],
        219: ["mac", "ios", "cli", "test", "tool"],
        220: ["mac", "ios", "cli", "test", "tool"],
        221: ["mac", "ios", "cli", "test", "tool"],
        222: ["mac", "ios", "cli", "test", "tool"],
        223: ["mac", "ios", "cli", "test", "tool"],
        224: ["mac", "ios", "cli", "test", "tool"],
        225: ["mac", "ios", "cli", "test", "tool"],
        226: ["mac", "ios", "cli", "test", "tool"],
        227: ["mac", "ios", "cli", "test", "tool"],
        228: ["mac", "ios", "cli", "test", "tool"],
        229: ["mac", "ios", "cli", "test", "tool"],
        230: ["mac", "ios", "cli", "test", "tool"],
        231: ["mac", "ios", "cli", "test", "tool"],
        232: ["mac", "ios", "cli", "test", "tool"],
        233: ["mac", "ios", "cli", "test", "tool"],
        234: ["mac", "ios", "cli", "test", "tool"],
    ]
}
