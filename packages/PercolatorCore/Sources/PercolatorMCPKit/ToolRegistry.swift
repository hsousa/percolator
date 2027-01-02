import Foundation
import PercolatorProtocol

/// The daemon, as the tools see it: everything is scoped to the session the token was minted for.
public protocol ToolContext: Sendable {
    func openBrowser(url: String, path: String?, region: LayoutRegion?) async throws -> BrowserTab
    func browserTabs() async throws -> [BrowserTab]

    // Workspace tools (#67, ADR 0001): this session's layout. The daemon allows only its own session, never closing or
    // moving agent/tasks tabs.
    /// The session as last seen (welcome, `session.upserted`, answers).
    func session() async throws -> Session
    /// The agent this server was launched for (`PERCOLATOR_MCP_AGENT`); nil when the launch didn't say.
    var agentID: AgentID? { get }
    /// One `layout.apply` batch; answers the session after it.
    func applyLayout(_ ops: [LayoutOp]) async throws -> Session
    /// `ops` (a `TabClose` batch) closing `surface`; a resend finding it gone already is success. A browser tab goes
    /// with its surface.
    func closeTab(_ surface: Surface, ops: [LayoutOp]) async throws
    /// `layout.reveal`: windows showing the session select the tab, its region un-collapsed.
    func reveal(_ surface: Surface) async throws
    /// `layout.reveal` with a range (#1174): also selects it in the preview tab's editor. Resent (showing twice = once).
    func reveal(_ surface: Surface, selection: EditorLineRange) async throws
    /// `editor.selection` (#1174): the person's editor carets/selections in this session, newest first. Resent (a read).
    func editorSelections() async throws -> EditorSelections
    /// `terminal.open` (a plain shell, or a configured preset); the tab lands in the bottom region. Never resent.
    func openTerminal(preset: String?) async throws -> TerminalInfo
    /// `terminal.close`: ends the shell, its tab goes with it; a resend finding it gone already is success.
    func closeTerminal(_ id: TerminalID) async throws
    /// `preview.open` (#478, ADR 0004): the session's preview tab on `path` (the daemon checks its read scope; this call
    /// touches the path), new in `region` (nil: side) or the file's existing tab where it is.
    func openPreview(path: String, region: LayoutRegion?) async throws -> PreviewTab
    /// `panel.list` (#1426): the panels this session can open.
    func panels() async throws -> [PanelInfo]
    /// `panel.open`: the session's tab of `name` with `props` (an equal one is reused), new in `region`.
    func openPanel(name: String, props: [String: JSONValue]?, region: LayoutRegion?) async throws -> PanelTab
    /// `panel.check`: one run of `name` without a tab. Never resent (a lost answer may have run the program).
    func checkPanel(name: String, props: [String: JSONValue]?, state: [String: JSONValue]?, event: JSONValue?, screenshot: PanelPictureRequest?) async throws -> PanelCheckResult
    /// `panel.view`: the tab's current view.
    func panelView(_ tab: PanelTabID) async throws -> PanelView
    func renameSession(title: String) async throws
    /// `session.report` (#698) for this session: its outcome. Resent after a lost connection (the same report twice is one report).
    /// An unconfirmed `done` the daemon found work left for (#1120) answers `.unconfirmed` with its message, nothing stored.
    func reportSession(state: SessionOutcomeState, summary: String, confirm: Bool) async throws -> SessionReportAnswer
    /// `session.spawn` (#699): asks the daemon (and through it the person) for a child session of this one. Never resent
    /// after a lost connection: the first request may have created the child.
    func spawnSession(prompt: String, base: String?, projectRoot: Bool?, provider: String?, model: String?, effort: String?, completion: String?, project: ProjectID?) async throws -> SpawnedSession
    func planSessions(summary: String, mode: SpawnPlanMode, items: [SpawnPlanDraftItem]) async throws -> SpawnPlan
    /// `session.list` (#701): every live session on this host, metadata only. Resent after a lost connection: it only reads.
    func listSessions() async throws -> SessionDigests
    /// `session.send` (#701): messages the live session `to` (`host:local`; nil = this one, #1454), its agent `agent` when named.
    /// Never resent after a lost connection: the first request may have been delivered.
    func sendSession(to: String?, agent: String?, text: String) async throws -> SessionSent
    /// `session.spawn` `asAgent` (#1454): asks for an agent in this session. Never resent, as `spawnSession`.
    func addAgent(prompt: String, name: String?, provider: String?, model: String?, effort: String?, completion: String?) async throws -> AddedAgent
    /// `agent.close` (#1454) of an agent this one added; `stopWork` also while it works. Never resent.
    func closeAgent(_ id: String, stopWork: Bool) async throws
    /// `session.stop` (#702): interrupts the turn of a child session this one created. Resent after a lost connection
    /// (stopping twice is the same as once).
    func stopSession(_ id: String) async throws
    /// `session.archive` (#702) of a child session this one created: removes its worktree only when clean and merged, else
    /// archives it and keeps the worktree, naming why. Never forced; never resent after a lost connection.
    func archiveSession(_ id: String) async throws -> ArchivedSession
    /// `mergeQueue.submit` of this session's `HEAD` (#1591). Never resent.
    func submitToMergeQueue(verify: String?, verified: Bool, outcome: SessionOutcomeState, summary: String) async throws -> MergeQueueTicket
    /// `mergeQueue.status` of this session. Resent (a read).
    func mergeQueueStatus() async throws -> MergeQueueTicket
    /// `mergeQueue.remove` of this session's work. Never resent.
    func removeFromMergeQueue() async throws -> MergeQueueTicket
    /// `agent.compact` (#905) of the agent this server was launched for: queues its compaction behind the running turn.
    /// Resent after a lost connection (a compaction already queued answers `alreadyQueued`).
    func compactSession(focus: String?, minTokens: Int?, next: String?) async throws -> AgentCompactResult

    // Disk tools (#810, ADR 0018): this session's checkout only (the daemon refuses anything else).
    /// `disk.usage` scoped to this session: scanned now.
    func diskUsage() async throws -> DiskUsage
    /// `disk.reclaim` of the declared rules (`automatic`) over this session's checkout.
    func diskPrune(dryRun: Bool) async throws -> DiskReclaimResult

    // Project tools (#1382): this session's project only (the daemon refuses anything else).
    /// `project.settings`: the project after writing `changes` (empty = read) into the User layer, or Shared when `shared`.
    /// Resent after a lost connection: a set or unset written twice is written once.
    func projectSettings(changes: [ProjectSettingKey: SettingChange], shared: Bool) async throws -> Project
    /// `project.testSetup` (#1383): the project's setup tried in a worktree the daemon makes and removes. Takes minutes.
    func testProjectSetup() async throws -> ProjectSetupTest
    /// `project.recordSetup` (#1731): the files the setup relies on; both nil = the person kept it as it is.
    func recordProjectSetup(files: [String]?, toolFiles: [String]?) async throws

    /// `session.requestProject` (#1732, ADR 0078): asks the person for a project. Never resent after a lost connection: the
    /// person may have answered the first request already.
    func requestProject(
        _ kind: ProjectRequest.Kind, path: String?, url: String?, name: String?, space: String?, location: String?, reason: String
    ) async throws -> ProjectRequested

    /// `disk.skipped` of this session's project (#1734). Resent after a lost connection: it only reads.
    func diskSkipped() async throws -> DiskSkipped

    // History tools (#1150, ADR 0037): the host's stored conversations, as far as `agent.historyAccess` lets the daemon
    // answer. Both only read: resent after a lost connection.
    func searchHistory(_ params: HistorySearchParams) async throws -> HistorySearchResults
    func readHistory(_ params: HistoryReadParams) async throws -> HistoryReadPage

    // Browser page tools (#318): one CDP call on a tab this session holds (the daemon checks the method allowlist,
    // takeover and pacing; a page-side CDP error is the answer's `error`), and the tab's navigation. `resend` false:
    // never sent again after a lost connection (it may have reached the page). `reads`: a script that only reads, so it runs
    // while the person holds the tab (#1680). `pointer`: where it acts, for the cursor the person sees (#1682).
    func browserCDP(
        tab: BrowserTabID, method: String, params: JSONValue?, resend: Bool, reads: Bool, pointer: BrowserAgentPointer?
    ) async throws -> BrowserCdpResult
    func navigateBrowser(tab: BrowserTabID, url: String) async throws
    func browserHistory(tab: BrowserTabID, step: BrowserHistoryStep) async throws

    // Simulator tools (#291): every call names its device; `udid` resolution happens in `SimulatorTools`.
    func simulators() async throws -> [SimulatorDevice]
    /// Boots the device if needed (waiting until booted), holds it, and shows it in the session's simulator tab: its own
    /// tab, else (#1349) unless `newTab` an existing tab switched to it (`SimulatorTools.tabToSwitch`), else a new one.
    func openSimulator(udid: String, newTab: Bool) async throws -> SimulatorOpened
    /// Releases the hold and shuts the device down; tabs untouched (`simulator_close` closes them).
    func closeSimulator(udid: String) async throws
    /// Whether the host's `xcslot.simIsolation` is on (omitted udids then resolve among the session's own simulators).
    func simulatorIsolation() async throws -> Bool
    /// The session checkout's private simulator of device type `type` (a name; nil = the default type), created when
    /// missing (`simulator.ensure`).
    func ensureSimulator(type: String?) async throws -> SimulatorDevice
    /// The session's own simulator this tool process opened last (#1256), which omitted udids target; nil when none.
    /// Memory only: a new process starts without one.
    func currentSimulator() async -> String?
    func setCurrentSimulator(_ udid: String?) async
    /// PNG bytes.
    func simulatorScreenshot(udid: String) async throws -> Data
    /// One input batch (pointer 0, normalised 0–1, ≤ 64 events).
    func simulatorTouch(udid: String, events: [SimulatorTouch]) async throws
    /// One whole gesture (a swipe): `batches` in order, `sleep(spacing)` before each batch after the second, run as one
    /// input section (no other input interleaves on the pointer). A failure or cancellation after the first batch lifts
    /// the finger first (`SimulatorGesture.perform`).
    func simulatorGesture(udid: String, batches: [[SimulatorTouch]], spacing: Duration, sleep: @escaping SimulatorSleeper) async throws
    func simulatorText(udid: String, text: String, keys: [String]) async throws
    func simulatorButton(udid: String, name: SimulatorButton) async throws
    func simulatorFold(udid: String, angle: Double) async throws
    /// One turn `direction`, or the turns to `orientation` (exactly one given); where the device landed.
    func simulatorRotate(udid: String, direction: SimulatorRotateDirection?, orientation: SimulatorOrientation?) async throws -> SimulatorRotated
    /// Restarts the device's worker (`simulator.recover`).
    func simulatorRecover(udid: String) async throws
    /// Releases the hold, shuts the device down unless it already is, then erases it (`simulator.erase`).
    func eraseSimulator(udid: String) async throws
    /// Pins booted simulators for `minutes` (nil = the default; `udid` nil = every booted one of this session's checkout); the daemon resolves them (`simulator.keep`).
    func keepSimulator(udid: String?, minutes: Int?) async throws -> SimulatorKept
    /// This session's checkout's slimmed simulator services, after writing `set`/`unset` into its `.percolator.json`
    /// (`simulator.services`).
    func simulatorServices(set: [String: Bool], unset: [String], requires: [String]) async throws -> SimulatorServicesState
    func simulatorUITree(udid: String) async throws -> SimulatorUITree
    func simulatorControl(udid: String, setting: SimulatorSetting, value: String) async throws
    func simulatorApp(udid: String, action: SimulatorAppAction, value: String) async throws
}

/// What `openSimulator` answers: the device, and the session's simulator tab now showing it (`simulator_open` reveals it).
/// `replaced`: the device that tab showed before it was switched to this one (#1349); nil for a new or same-device tab.
public struct SimulatorOpened: Sendable, Equatable {
    /// A device a switched tab showed, and whether it was still booted then.
    public struct Replaced: Sendable, Equatable {
        public let udid: String
        public let booted: Bool
        public init(udid: String, booted: Bool) {
            self.udid = udid
            self.booted = booted
        }
    }

    public let device: SimulatorDevice
    public let tab: SimulatorTabID
    public let replaced: Replaced?

    public init(device: SimulatorDevice, tab: SimulatorTabID, replaced: Replaced? = nil) {
        self.device = device
        self.tab = tab
        self.replaced = replaced
    }
}

/// How a gesture waits between its batches (tests pass a recorder).
public typealias SimulatorSleeper = @Sendable (Duration) async throws -> Void

/// `browser_back` / `browser_forward` (#318), `browser_reload` (#666).
public enum BrowserHistoryStep: String, Sendable {
    case back, forward, reload
}

/// How `session.report` ended (#1120): stored, or refused `reportUnconfirmed` with the daemon's message (work is left in the
/// checkout: the agent reports `handoff` or confirms).
public enum SessionReportAnswer: Sendable, Equatable {
    case stored
    case unconfirmed(String)
}

/// A failure meant for the agent: its `message` becomes the tool result's text (`isError`).
public struct ToolError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    /// The daemon's refusal code when the error is one (#702: `session_archive` tells "branch unmerged" from a failure); not
    /// part of equality.
    public let code: ProtocolError.Code?

    public init(_ message: String, code: ProtocolError.Code? = nil) {
        self.message = message
        self.code = code
    }

    public static func == (lhs: ToolError, rhs: ToolError) -> Bool { lhs.message == rhs.message }

    public var description: String { message }
}

/// An image part of a tool result (MCP `image` content).
public struct ToolImage: Sendable, Equatable {
    public let data: Data
    public let mimeType: String

    public init(data: Data, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }
}

/// What `session_archive` did (#702): the child is archived either way; `worktreeKept` says why its worktree stayed.
public struct ArchivedSession: Sendable, Equatable {
    public var worktreeKept: String?
    public init(worktreeKept: String? = nil) {
        self.worktreeKept = worktreeKept
    }
}

/// What `session_create` did (#699, #1069): the child it made (wire id `host:local` and name), or the request waiting in
/// the session's pending plan for the person.
public enum SpawnedSession: Sendable, Equatable {
    case created(id: String, name: String)
    case pending(planID: String)
}

/// What `agent_create` did (#1454): the agent it added (`problem`: why its prompt didn't start), or the request waiting in the
/// session's pending plan for the person.
public enum AddedAgent: Sendable, Equatable {
    case created(id: String, name: String?, problem: String? = nil)
    case pending(planID: String)
}

public struct ToolResult: Sendable, Equatable {
    public let text: String
    public let isError: Bool
    /// Sent after the text part, each as `{"type":"image","data":<base64>,"mimeType":…}`.
    public let images: [ToolImage]

    public init(text: String, isError: Bool = false, images: [ToolImage] = []) {
        self.text = text
        self.isError = isError
        self.images = images
    }

    /// The `tools/call` result object.
    var json: JSONValue {
        let textPart: JSONValue = .object(["type": .string("text"), "text": .string(text)])
        let imageParts: [JSONValue] = images.map {
            .object(["type": .string("image"), "data": .string($0.data.base64EncodedString()), "mimeType": .string($0.mimeType)])
        }
        return .object(["content": .array([textPart] + imageParts), "isError": .bool(isError)])
    }

    /// Any error a handler throws, worded for the agent: a `ToolError`'s or a daemon `ProtocolError`'s message as is.
    static func failure(_ error: any Error) -> ToolResult {
        switch error {
        case let error as ToolError: ToolResult(text: worded(error.message, code: error.code), isError: true)
        case let error as ProtocolError: ToolResult(text: worded(error.message, code: error.code), isError: true)
        default: ToolResult(text: "Tool failed: \(error)", isError: true)
        }
    }

    /// A fused simulator worker's refusal names the tool that restarts it (#1286).
    private static func worded(_ message: String, code: ProtocolError.Code?) -> String {
        code == .workerFuse ? "\(message). simulator_recover restarts it." : message
    }
}

public struct ToolDefinition: Sendable {
    public let name: String
    public let description: String
    /// A JSON Schema object (`type: object`).
    public let inputSchema: JSONValue
    public let handler: @Sendable (JSONValue, any ToolContext) async throws -> ToolResult

    public init(
        name: String, description: String, inputSchema: JSONValue,
        handler: @escaping @Sendable (JSONValue, any ToolContext) async throws -> ToolResult
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.handler = handler
    }

    /// Runs the handler; a thrown error becomes an `isError` result, never a JSON-RPC error.
    func call(_ arguments: JSONValue, context: any ToolContext) async -> ToolResult {
        do {
            return try await handler(arguments, context)
        } catch {
            return ToolResult.failure(error)
        }
    }
}

public struct ToolRegistry: Sendable {
    public let tools: [ToolDefinition]

    public init(_ tools: [ToolDefinition]) {
        precondition(Set(tools.map(\.name)).count == tools.count, "tool names must be unique")
        self.tools = tools
    }

    public static func browser() -> ToolRegistry {
        ToolRegistry(BrowserTools.all)
    }

    public static func simulator() -> ToolRegistry {
        ToolRegistry(SimulatorTools.all)
    }

    public static func workspace() -> ToolRegistry {
        ToolRegistry(WorkspaceTools.all)
    }

    public static func disk() -> ToolRegistry {
        ToolRegistry(DiskTools.all)
    }

    public static func history() -> ToolRegistry {
        ToolRegistry(HistoryTools.all)
    }

    public static func editor() -> ToolRegistry {
        ToolRegistry(EditorTools.all)
    }

    public static func project() -> ToolRegistry {
        ToolRegistry(ProjectTools.all)
    }

    public static func mergeQueue() -> ToolRegistry {
        ToolRegistry(MergeQueueTools.all)
    }

    public static func panel() -> ToolRegistry {
        ToolRegistry(PanelTools.all)
    }

    /// What `percolator-mcp` serves: the browser tools, the simulator tools, the workspace tools, the disk tools, the
    /// history tools, the editor tools, the project tools, the panel tools, then the merge queue tools.
    public static func all() -> ToolRegistry {
        ToolRegistry(
            BrowserTools.all + SimulatorTools.all + WorkspaceTools.all + DiskTools.all + HistoryTools.all + EditorTools.all + ProjectTools.all
                + PanelTools.all + MergeQueueTools.all)
    }

    public func tool(named name: String) -> ToolDefinition? {
        tools.first { $0.name == name }
    }

    /// The `tools/list` result object.
    var listJSON: JSONValue {
        .object(["tools": .array(tools.map { tool in
            .object([
                "name": .string(tool.name), "description": .string(tool.description), "inputSchema": tool.inputSchema,
            ])
        })])
    }
}

extension ToolContext {
    /// A call that isn't marked as reading: page input, a script that acts, or a `Page.*` read the daemon knows by its method.
    func browserCDP(
        tab: BrowserTabID, method: String, params: JSONValue?, resend: Bool, pointer: BrowserAgentPointer? = nil
    ) async throws -> BrowserCdpResult {
        try await browserCDP(tab: tab, method: method, params: params, resend: resend, reads: false, pointer: pointer)
    }

    func browserCDP(tab: BrowserTabID, method: String, params: JSONValue?, resend: Bool, reads: Bool) async throws -> BrowserCdpResult {
        try await browserCDP(tab: tab, method: method, params: params, resend: resend, reads: reads, pointer: nil)
    }
}
