import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore
@testable import PercolatorMCPKit

/// The browser page tools' context over a real host (no daemon, #318): CDP straight to the client; the rest is unused.
/// `tabs` stand in for the daemon's tab cache: the page tools refuse a tab it doesn't hold (#1164, #1320).
actor HostToolContext: ToolContext {
    static let host = HostID(rawValue: "real")
    static let unused = ToolError("not used by this test")
    let client: BrowserHostClient
    let tabs: [String]

    init(client: BrowserHostClient, tabs: [String]) {
        self.client = client
        self.tabs = tabs
    }

    func browserCDP(
        tab: BrowserTabID, method: String, params: JSONValue?, resend: Bool, reads: Bool, pointer: BrowserAgentPointer?
    ) async throws -> BrowserCdpResult {
        let call = BrowserCdpParams(tabID: tab, method: method, params: params)
        let reply = try await client.send(BrowserHostRequest(op: BrowserHostOp.cdp, tab: tab.local, args: ["m": try call.hostMessage()]))
        return try BrowserCdpResult(hostAnswer: reply.result?["m"])
    }
    func navigateBrowser(tab: BrowserTabID, url: String) async throws { try await client.navigate(tab: tab.local, url: url, origin: .agent) }
    func browserHistory(tab: BrowserTabID, step: BrowserHistoryStep) async throws { throw Self.unused }
    func openBrowser(url: String, path: String?, region: LayoutRegion?) async throws -> BrowserTab { throw Self.unused }
    func browserTabs() async throws -> [BrowserTab] { tabs.map { BrowserTab(id: BrowserTabID(host: Self.host, local: $0), url: "") } }
    nonisolated var agentID: AgentID? { nil }
    func session() async throws -> Session { throw Self.unused }
    func applyLayout(_ ops: [LayoutOp]) async throws -> Session { throw Self.unused }
    func closeTab(_ surface: Surface, ops: [LayoutOp]) async throws { throw Self.unused }
    func reveal(_ surface: Surface) async throws { throw Self.unused }
    func reveal(_ surface: Surface, selection: EditorLineRange) async throws { throw Self.unused }
    func editorSelections() async throws -> EditorSelections { throw Self.unused }
    func openTerminal(preset: String?) async throws -> TerminalInfo { throw Self.unused }
    func closeTerminal(_ id: TerminalID) async throws { throw Self.unused }
    func openPreview(path: String, region: LayoutRegion?) async throws -> PreviewTab { throw Self.unused }
    func renameSession(title: String) async throws { throw Self.unused }
    func reportSession(state: SessionOutcomeState, summary: String, confirm: Bool) async throws -> SessionReportAnswer { throw Self.unused }
    func spawnSession(prompt: String, base: String?, projectRoot: Bool?, provider: String?, model: String?, effort: String?, completion: String?, project: ProjectID?) async throws -> SpawnedSession { throw Self.unused }
    func planSessions(summary: String, mode: SpawnPlanMode, items: [SpawnPlanDraftItem]) async throws -> SpawnPlan { throw Self.unused }
    func listSessions() async throws -> SessionDigests { throw Self.unused }
    func sendSession(to: String?, agent: String?, text: String) async throws -> SessionSent { throw Self.unused }
    func addAgent(prompt: String, name: String?, provider: String?, model: String?, effort: String?, completion: String?) async throws -> AddedAgent { throw Self.unused }
    func closeAgent(_ id: String, stopWork: Bool) async throws { throw Self.unused }
    func stopSession(_ id: String) async throws { throw Self.unused }
    func archiveSession(_ id: String) async throws -> ArchivedSession { throw Self.unused }
    func submitToMergeQueue(verify: String?, verified: Bool, outcome: SessionOutcomeState, summary: String) async throws -> MergeQueueTicket { throw Self.unused }
    func mergeQueueStatus() async throws -> MergeQueueTicket { throw Self.unused }
    func removeFromMergeQueue() async throws -> MergeQueueTicket { throw Self.unused }
    func compactSession(focus: String?, minTokens: Int?, next: String?) async throws -> AgentCompactResult { throw Self.unused }
    func diskUsage() async throws -> DiskUsage { throw Self.unused }
    func panels() async throws -> [PanelInfo] { throw Self.unused }
    func openPanel(name: String, props: [String: JSONValue]?, region: LayoutRegion?) async throws -> PanelTab { throw Self.unused }
    func checkPanel(name: String, props: [String: JSONValue]?, state: [String: JSONValue]?, event: JSONValue?, screenshot: PanelPictureRequest?) async throws -> PanelCheckResult {
        throw Self.unused
    }
    func panelView(_ tab: PanelTabID) async throws -> PanelView { throw Self.unused }
    func requestProject(
        _ kind: ProjectRequest.Kind, path: String?, url: String?, name: String?, space: String?, location: String?, reason: String
    ) async throws -> ProjectRequested { throw Self.unused }
    func diskSkipped() async throws -> DiskSkipped { throw Self.unused }
    func diskPrune(dryRun: Bool) async throws -> DiskReclaimResult { throw Self.unused }
    func projectSettings(changes: [ProjectSettingKey: SettingChange], shared: Bool) async throws -> Project { throw Self.unused }
    func testProjectSetup() async throws -> ProjectSetupTest { throw Self.unused }
    func recordProjectSetup(files: [String]?, toolFiles: [String]?) async throws { throw Self.unused }
    func searchHistory(_ params: HistorySearchParams) async throws -> HistorySearchResults { throw Self.unused }
    func readHistory(_ params: HistoryReadParams) async throws -> HistoryReadPage { throw Self.unused }
    func simulators() async throws -> [SimulatorDevice] { throw Self.unused }
    func openSimulator(udid: String, newTab: Bool) async throws -> SimulatorOpened { throw Self.unused }
    func closeSimulator(udid: String) async throws { throw Self.unused }
    func simulatorIsolation() async throws -> Bool { throw Self.unused }
    func ensureSimulator(type: String?) async throws -> SimulatorDevice { throw Self.unused }
    func currentSimulator() async -> String? { nil }
    func setCurrentSimulator(_ udid: String?) async {}
    func simulatorScreenshot(udid: String) async throws -> Data { throw Self.unused }
    func simulatorTouch(udid: String, events: [SimulatorTouch]) async throws { throw Self.unused }
    func simulatorGesture(udid: String, batches: [[SimulatorTouch]], spacing: Duration, sleep: @escaping SimulatorSleeper) async throws {
        throw Self.unused
    }
    func simulatorText(udid: String, text: String, keys: [String]) async throws { throw Self.unused }
    func simulatorButton(udid: String, name: SimulatorButton) async throws { throw Self.unused }
    func simulatorFold(udid: String, angle: Double) async throws { throw Self.unused }
    func simulatorRotate(udid: String, direction: SimulatorRotateDirection?, orientation: SimulatorOrientation?) async throws -> SimulatorRotated {
        throw Self.unused
    }
    func simulatorRecover(udid: String) async throws { throw Self.unused }
    func eraseSimulator(udid: String) async throws { throw Self.unused }
    func keepSimulator(udid: String?, minutes: Int?) async throws -> SimulatorKept { throw Self.unused }
    func simulatorServices(set: [String: Bool], unset: [String], requires: [String]) async throws -> SimulatorServicesState { throw Self.unused }
    func simulatorUITree(udid: String) async throws -> SimulatorUITree { throw Self.unused }
    func simulatorControl(udid: String, setting: SimulatorSetting, value: String) async throws { throw Self.unused }
    func simulatorApp(udid: String, action: SimulatorAppAction, value: String) async throws { throw Self.unused }
}

extension RealBrowserHostTests {
    /// The ref on the first snapshot line (trimmed) starting with `prefix`.
    static func ref(of prefix: String, in text: String) -> String? {
        text.split(separator: "\n")
            .first { $0.trimmingCharacters(in: .whitespaces).hasPrefix(prefix) }
            .flatMap { $0.firstMatch(of: /\[ref=(e\d+)\]/).map { String($0.1) } }
    }

    // 12 (#318)
    @Test func agentToolsSnapshotClickAndTypeOnTheTestPage() async throws {
        try await withHost { host in
            let mark = host.mark
            try await host.client.createTab(id: "a1", url: host.url("/agent.html"), width: 801, height: 601)
            _ = try await host.event(BrowserHostEventName.title, tab: "a1", after: mark) { $0.data["title"] == "Agent Tools Test" }
            let harness = MCPHarness(context: HostToolContext(client: host.client, tabs: ["a1"]))
            let tab = "\(HostToolContext.host.rawValue):a1"
            let snapshot = await harness.callTool(id: 1, "browser_snapshot", arguments: #"{"tab": "\#(tab)"}"#)
            let text = try #require(snapshot.text)
            #expect(snapshot.isError == false, "\(text)")
            #expect(text.hasPrefix(BrowserPage.untrustedLine))
            #expect(text.contains(#"heading "Agent tools" level=1"#), "\(text)")
            #expect(!text.contains("Hidden"), "\(text)")
            let add = try #require(Self.ref(of: #"button "Add one""#, in: text), "\(text)")
            let inner = try #require(Self.ref(of: #"button "Inner""#, in: text), "shadow root: \(text)")
            let name = try #require(Self.ref(of: #"textbox "Name""#, in: text), "\(text)")

            #expect(await harness.callTool(id: 2, "browser_click", arguments: #"{"tab": "\#(tab)", "ref": "\#(add)"}"#).isError == false)
            #expect(try await host.evaluate("a1", "window.__adds") as? Int == 1)
            #expect(await harness.callTool(id: 3, "browser_click", arguments: #"{"tab": "\#(tab)", "ref": "\#(inner)"}"#).isError == false)
            #expect(try await host.evaluate("a1", "window.__inner") as? Int == 1)

            let typed = mark
            let type = await harness.callTool(id: 4, "browser_type", arguments: #"{"tab": "\#(tab)", "ref": "\#(name)", "text": "hello", "submit": true}"#)
            #expect(type.isError == false, "\(type.text ?? "")")
            _ = try await host.event(BrowserHostEventName.title, tab: "a1", after: typed) { $0.data["title"] == "submitted hello" }

            let again = try #require(await harness.callTool(id: 5, "browser_snapshot", arguments: #"{"tab": "\#(tab)"}"#).text)
            #expect(Self.ref(of: #"button "Add one""#, in: again) == add, "an element keeps its ref across snapshots")
            #expect(again.contains(#"textbox "Name" [ref=\#(name)] value="hello""#), "\(again)")
            // Empty text clears a field that has text (select + Backspace), then typing again gives exactly the new text.
            #expect(try await host.evaluate("a1", "document.getElementById('name').value") as? String == "hello")
            let cleared = await harness.callTool(id: 6, "browser_type", arguments: #"{"tab": "\#(tab)", "ref": "\#(name)", "text": ""}"#)
            #expect(cleared.isError == false, "\(cleared.text ?? "")")
            #expect(try await host.evaluate("a1", "document.getElementById('name').value") as? String == "")
            let retyped = await harness.callTool(id: 7, "browser_type", arguments: #"{"tab": "\#(tab)", "ref": "\#(name)", "text": "x"}"#)
            #expect(retyped.isError == false, "\(retyped.text ?? "")")
            #expect(try await host.evaluate("a1", "document.getElementById('name').value") as? String == "x")
            await harness.finish()
        }
    }

    /// #1740. If the H.264 rows stop failing, the engine gained the codecs: update `browser_open`'s note and the docs.
    @Test func snapshotSaysWhichMediaFailedAndWhy() async throws {
        try await withHost { host in
            let mark = host.mark
            try await host.client.createTab(id: "m1", url: host.url("/media.html"), width: 801, height: 601)
            _ = try await host.event(BrowserHostEventName.title, tab: "m1", after: mark) { $0.data["title"] == "media settled" }
            let harness = MCPHarness(context: HostToolContext(client: host.client, tabs: ["m1"]))
            let text = try #require(await harness.callTool(
                id: 1, "browser_snapshot", arguments: #"{"tab": "\#(HostToolContext.host.rawValue):m1"}"#).text)
            await harness.finish()
            let errors = text.components(separatedBy: "\n").filter { $0.hasPrefix("Media error: ") }
            #expect(errors.count == 3, "\(text)")
            #expect(errors.contains { $0.contains("/h264.mp4\" failed: MediaError code 4") && $0.contains("DEMUXER_ERROR_NO_SUPPORTED_STREAMS") }, "\(text)")
            #expect(errors.contains { $0.contains("/h264.mp4?source\" failed: none of its sources") }, "\(text)")
            #expect(errors.contains { $0.hasPrefix("Media error: audio") && $0.contains("/missing.mp3") }, "\(text)")
            #expect(!text.contains("vp9.webm"), "\(text)")
        }
    }
}
