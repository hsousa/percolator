import Foundation
import PercolatorProtocol

/// percolator-mcp's configuration, from the environment the agent's MCP server entry sets.
public enum MCPLaunch {
    public static let socketVariable = "PERCOLATOR_MCP_SOCKET"
    public static let tokenVariable = "PERCOLATOR_MCP_TOKEN"
    /// The session id, wire form `host:local`.
    public static let sessionVariable = "PERCOLATOR_MCP_SESSION"
    /// The agent the server was launched for, wire form `host:local` (#67: marks its own tab, picks its tasks tab).
    /// Optional: missing or malformed = unknown.
    public static let agentVariable = "PERCOLATOR_MCP_AGENT"
    /// How work lands in the session's project, for an agent that gets it no other way (#1598). Optional.
    public static let landingVariable = "PERCOLATOR_MCP_LANDING"
    /// The tools `percolator-mcp` serves (browser, simulator, workspace).
    public static var registry: ToolRegistry { .all() }

    /// A `DaemonSession` for a complete environment. Otherwise the problem is logged once and every tool call fails
    /// with it, so the agent sees why rather than a server that won't start.
    public static func context(environment: [String: String], log: (String) -> Void = { _ in }) -> any ToolContext {
        let missing = [socketVariable, tokenVariable, sessionVariable].filter { (environment[$0] ?? "").isEmpty }
        let problem: String
        if !missing.isEmpty {
            problem = "Percolator tools aren't configured: \(missing.joined(separator: ", ")) not set"
        } else if let socket = environment[socketVariable], let token = environment[tokenVariable],
                  let session = environment[sessionVariable].flatMap(SessionID.init(string:)) {
            let agent = environment[agentVariable].flatMap(AgentID.init(string:))
            return DaemonSession(socket: URL(fileURLWithPath: socket), token: token, sessionID: session, agentID: agent)
        } else {
            problem = "Percolator tools aren't configured: \(sessionVariable) is not a session id"
        }
        log(problem)
        return UnavailableContext(message: problem)
    }
}

/// A context whose every call fails with `message`.
struct UnavailableContext: ToolContext {
    let message: String

    func openBrowser(url: String, path: String?, region: LayoutRegion?) async throws -> BrowserTab { throw ToolError(message) }
    func browserTabs() async throws -> [BrowserTab] { throw ToolError(message) }
    var agentID: AgentID? { nil }
    func session() async throws -> Session { throw ToolError(message) }
    func applyLayout(_ ops: [LayoutOp]) async throws -> Session { throw ToolError(message) }
    func closeTab(_ surface: Surface, ops: [LayoutOp]) async throws { throw ToolError(message) }
    func reveal(_ surface: Surface) async throws { throw ToolError(message) }
    func reveal(_ surface: Surface, selection: EditorLineRange) async throws { throw ToolError(message) }
    func editorSelections() async throws -> EditorSelections { throw ToolError(message) }
    func openTerminal(preset: String?) async throws -> TerminalInfo { throw ToolError(message) }
    func openPreview(path: String, region: LayoutRegion?) async throws -> PreviewTab { throw ToolError(message) }
    func renameSession(title: String) async throws { throw ToolError(message) }
    func reportSession(state: SessionOutcomeState, summary: String, confirm: Bool) async throws -> SessionReportAnswer { throw ToolError(message) }
    func spawnSession(prompt: String, base: String?, projectRoot: Bool?, provider: String?, model: String?, effort: String?, completion: String?, project: ProjectID?) async throws -> SpawnedSession { throw ToolError(message) }
    func planSessions(summary: String, mode: SpawnPlanMode, items: [SpawnPlanDraftItem]) async throws -> SpawnPlan { throw ToolError(message) }
    func listSessions() async throws -> SessionDigests { throw ToolError(message) }
    func sendSession(to: String?, agent: String?, text: String) async throws -> SessionSent { throw ToolError(message) }
    func addAgent(prompt: String, name: String?, provider: String?, model: String?, effort: String?, completion: String?) async throws -> AddedAgent { throw ToolError(message) }
    func closeAgent(_ id: String, stopWork: Bool) async throws { throw ToolError(message) }
    func stopSession(_ id: String) async throws { throw ToolError(message) }
    func archiveSession(_ id: String) async throws -> ArchivedSession { throw ToolError(message) }
    func submitToMergeQueue(verify: String?, verified: Bool, outcome: SessionOutcomeState, summary: String) async throws -> MergeQueueTicket {
        throw ToolError(message)
    }
    func mergeQueueStatus() async throws -> MergeQueueTicket { throw ToolError(message) }
    func removeFromMergeQueue() async throws -> MergeQueueTicket { throw ToolError(message) }
    func compactSession(focus: String?, minTokens: Int?, next: String?) async throws -> AgentCompactResult { throw ToolError(message) }
    func diskUsage() async throws -> DiskUsage { throw ToolError(message) }
    func panels() async throws -> [PanelInfo] { throw ToolError(message) }
    func openPanel(name: String, props: [String: JSONValue]?, region: LayoutRegion?) async throws -> PanelTab { throw ToolError(message) }
    func checkPanel(name: String, props: [String: JSONValue]?, state: [String: JSONValue]?, event: JSONValue?, screenshot: PanelPictureRequest?) async throws -> PanelCheckResult {
        throw ToolError(message)
    }
    func panelView(_ tab: PanelTabID) async throws -> PanelView { throw ToolError(message) }
    func projectSettings(changes: [ProjectSettingKey: SettingChange], shared: Bool) async throws -> Project { throw ToolError(message) }
    func testProjectSetup() async throws -> ProjectSetupTest { throw ToolError(message) }
    func recordProjectSetup(files: [String]?, toolFiles: [String]?) async throws { throw ToolError(message) }
    func requestProject(
        _ kind: ProjectRequest.Kind, path: String?, url: String?, name: String?, space: String?, location: String?, reason: String
    ) async throws -> ProjectRequested { throw ToolError(message) }
    func diskSkipped() async throws -> DiskSkipped { throw ToolError(message) }
    func diskPrune(dryRun: Bool) async throws -> DiskReclaimResult { throw ToolError(message) }
    func searchHistory(_ params: HistorySearchParams) async throws -> HistorySearchResults { throw ToolError(message) }
    func readHistory(_ params: HistoryReadParams) async throws -> HistoryReadPage { throw ToolError(message) }
    func closeTerminal(_ id: TerminalID) async throws { throw ToolError(message) }
    func browserCDP(
        tab: BrowserTabID, method: String, params: JSONValue?, resend: Bool, reads: Bool, pointer: BrowserAgentPointer?
    ) async throws -> BrowserCdpResult {
        throw ToolError(message)
    }
    func navigateBrowser(tab: BrowserTabID, url: String) async throws { throw ToolError(message) }
    func browserHistory(tab: BrowserTabID, step: BrowserHistoryStep) async throws { throw ToolError(message) }
    func simulators() async throws -> [SimulatorDevice] { throw ToolError(message) }
    func openSimulator(udid: String, newTab: Bool) async throws -> SimulatorOpened { throw ToolError(message) }
    func closeSimulator(udid: String) async throws { throw ToolError(message) }
    func simulatorIsolation() async throws -> Bool { throw ToolError(message) }
    func ensureSimulator(type: String?) async throws -> SimulatorDevice { throw ToolError(message) }
    func currentSimulator() async -> String? { nil }
    func setCurrentSimulator(_ udid: String?) async {}
    func simulatorScreenshot(udid: String) async throws -> Data { throw ToolError(message) }
    func simulatorTouch(udid: String, events: [SimulatorTouch]) async throws { throw ToolError(message) }
    func simulatorGesture(udid: String, batches: [[SimulatorTouch]], spacing: Duration, sleep: @escaping SimulatorSleeper) async throws {
        throw ToolError(message)
    }
    func simulatorText(udid: String, text: String, keys: [String]) async throws { throw ToolError(message) }
    func simulatorButton(udid: String, name: SimulatorButton) async throws { throw ToolError(message) }
    func simulatorFold(udid: String, angle: Double) async throws { throw ToolError(message) }
    func simulatorRotate(udid: String, direction: SimulatorRotateDirection?, orientation: SimulatorOrientation?) async throws -> SimulatorRotated {
        throw ToolError(message)
    }
    func simulatorRecover(udid: String) async throws { throw ToolError(message) }
    func eraseSimulator(udid: String) async throws { throw ToolError(message) }
    func keepSimulator(udid: String?, minutes: Int?) async throws -> SimulatorKept { throw ToolError(message) }
    func simulatorServices(set: [String: Bool], unset: [String], requires: [String]) async throws -> SimulatorServicesState { throw ToolError(message) }
    func simulatorUITree(udid: String) async throws -> SimulatorUITree { throw ToolError(message) }
    func simulatorControl(udid: String, setting: SimulatorSetting, value: String) async throws { throw ToolError(message) }
    func simulatorApp(udid: String, action: SimulatorAppAction, value: String) async throws { throw ToolError(message) }
}
