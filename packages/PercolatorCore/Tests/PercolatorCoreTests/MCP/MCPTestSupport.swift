import Foundation
import Testing
import PercolatorProtocol
import PercolatorMCPKit

/// A scripted `ToolContext`: records calls, answers from `tabs`, fails with `failure` when set. `openBrowser` waits for
/// a `browserTabs` call first when `openWaitsForList` (to prove two requests are in flight at once).
actor FakeToolContext: ToolContext {
    static let host = HostID(rawValue: "mac")
    var tabs: [BrowserTab] = []
    var failure: (any Error)?
    var opened: [(url: String, region: LayoutRegion?)] = []
    var closed: [BrowserTabID] = []
    var listed = 0
    private let openWaitsForList: Bool
    private var listWaiters: [CheckedContinuation<Void, Never>] = []

    init(tabs: [BrowserTab] = [], openWaitsForList: Bool = false) {
        self.tabs = tabs
        self.openWaitsForList = openWaitsForList
    }

    func fail(with error: (any Error)?) { failure = error }

    func openBrowser(url: String, region: LayoutRegion?) async throws -> BrowserTab {
        if openWaitsForList && listed == 0 {
            await withCheckedContinuation { listWaiters.append($0) }
        }
        if let failure { throw failure }
        opened.append((url, region))
        let tab = BrowserTab(id: BrowserTabID(host: Self.host, local: "t\(opened.count)"), url: url)
        tabs.append(tab)
        return tab
    }

    func browserTabs() async throws -> [BrowserTab] {
        listed += 1
        let waiters = listWaiters
        listWaiters = []
        waiters.forEach { $0.resume() }
        if let failure { throw failure }
        return tabs
    }

    func closeBrowser(tab: BrowserTabID) async throws {
        if let failure { throw failure }
        closed.append(tab)
        tabs.removeAll { $0.id == tab }
    }

    // MARK: browser pages (#318)

    struct CdpCall: Equatable, Sendable {
        var tab: BrowserTabID
        var method: String
        var params: JSONValue?
        var resend: Bool
    }

    enum PageCall: Equatable, Sendable {
        case navigate(BrowserTabID, String), back(BrowserTabID), forward(BrowserTabID)
    }

    var cdpCalls: [CdpCall] = []
    var pageCalls: [PageCall] = []
    private var cdpResponder: @Sendable (CdpCall) throws -> BrowserCdpResult = { _ in BrowserCdpResult(result: .object([:])) }

    /// Awaited by every CDP call after it is recorded and before it is answered (a slow daemon: sleeps on a `ManualClock`).
    private var cdpDelay: (@Sendable (CdpCall) async throws -> Void)?
    func delayCDP(_ delay: @escaping @Sendable (CdpCall) async throws -> Void) { cdpDelay = delay }

    func respondToCDP(_ responder: @escaping @Sendable (CdpCall) throws -> BrowserCdpResult) { cdpResponder = responder }
    func setTabs(_ tabs: [BrowserTab]) { self.tabs = tabs }

    func browserCDP(tab: BrowserTabID, method: String, params: JSONValue?, resend: Bool) async throws -> BrowserCdpResult {
        let call = CdpCall(tab: tab, method: method, params: params, resend: resend)
        cdpCalls.append(call)
        if let failure { throw failure }
        if let cdpDelay { try await cdpDelay(call) }
        return try cdpResponder(call)
    }

    /// Thrown once by the next navigate/back/forward (after it is recorded, or instead of failing every call).
    private var nextPageFailure: (any Error)?
    func failNextPageCall(_ error: any Error) { nextPageFailure = error }

    func navigateBrowser(tab: BrowserTabID, url: String) async throws {
        pageCalls.append(.navigate(tab, url))
        if let once = nextPageFailure {
            nextPageFailure = nil
            throw once
        }
        if let failure { throw failure }
    }

    func browserHistory(tab: BrowserTabID, step: BrowserHistoryStep) async throws {
        pageCalls.append(step == .back ? .back(tab) : .forward(tab))
        if let failure { throw failure }
    }

    // MARK: simulators

    /// One simulator call, as recorded.
    enum SimulatorCall: Equatable {
        case list, open(String), close(String), screenshot(String), touch(String, [SimulatorTouch]), text(String, String, [String])
        case button(String, SimulatorButton), uiTree(String), control(String, SimulatorSetting, String)
        case app(String, SimulatorAppAction, String)
        case fold(String, Double)
    }

    var devices: [SimulatorDevice] = []
    var simulatorCalls: [SimulatorCall] = []
    var tree = SimulatorUITree(width: 402, height: 874, elements: [])
    var png = Data()
    /// Touch batches (0-based, counted over every touch call) that throw `touchFailure` after being recorded.
    var failingTouches: Set<Int> = []
    var touchFailure: any Error = ToolError("touch failed")
    private var touchCount = 0

    /// Thrown once by the next recorded call (after it is recorded).
    private var nextFailure: (any Error)?
    func failNextSimulatorCall(_ error: any Error) { nextFailure = error }
    func setDevices(_ devices: [SimulatorDevice]) { self.devices = devices }
    func setTree(_ tree: SimulatorUITree) { self.tree = tree }
    func setPNG(_ png: Data) { self.png = png }
    func failTouches(_ indices: Set<Int>, with error: any Error) {
        failingTouches = indices
        touchFailure = error
    }
    /// Every call but `list` (what reached the "daemon" for a device).
    var deviceCalls: [SimulatorCall] { simulatorCalls.filter { $0 != .list } }

    private func record(_ call: SimulatorCall) throws {
        simulatorCalls.append(call)
        if let once = nextFailure {
            nextFailure = nil
            throw once
        }
        if let failure { throw failure }
    }

    func simulators() async throws -> [SimulatorDevice] {
        try record(.list)
        return devices
    }

    func openSimulator(udid: String) async throws -> SimulatorDevice {
        try record(.open(udid))
        return devices.first { $0.udid == udid } ?? SimulatorDevice(udid: udid, name: "Device", runtime: "iOS 27.0", state: .booted, isAvailable: true)
    }

    func closeSimulator(udid: String) async throws { try record(.close(udid)) }

    func simulatorScreenshot(udid: String) async throws -> Data {
        try record(.screenshot(udid))
        return png
    }

    func simulatorTouch(udid: String, events: [SimulatorTouch]) async throws {
        try record(.touch(udid, events))
        defer { touchCount += 1 }
        if failingTouches.contains(touchCount) { throw touchFailure }
    }

    func simulatorGesture(udid: String, batches: [[SimulatorTouch]], spacing: Duration, sleep: @escaping SimulatorSleeper) async throws {
        try await SimulatorGesture.perform(batches: batches, spacing: spacing, sleep: sleep) { _, batch in
            try await self.simulatorTouch(udid: udid, events: batch)
        } lift: { touch in
            await Task { try? await self.simulatorTouch(udid: udid, events: [touch]) }.value
        }
    }

    func simulatorText(udid: String, text: String, keys: [String]) async throws { try record(.text(udid, text, keys)) }
    func simulatorButton(udid: String, name: SimulatorButton) async throws { try record(.button(udid, name)) }

    func simulatorUITree(udid: String) async throws -> SimulatorUITree {
        try record(.uiTree(udid))
        return tree
    }

    func simulatorControl(udid: String, setting: SimulatorSetting, value: String) async throws {
        try record(.control(udid, setting, value))
    }

    func simulatorApp(udid: String, action: SimulatorAppAction, value: String) async throws {
        try record(.app(udid, action, value))
    }

    func simulatorFold(udid: String, angle: Double) async throws { try record(.fold(udid, angle)) }
}

/// An `MCPServer` running over in-memory lines: `send` a line, `next()` reads the next line it wrote.
final class MCPHarness: Sendable {
    let input: AsyncStream<Data>.Continuation
    private let outputs: AsyncStream<Data>
    let run: Task<Void, Never>
    private let iterator = IteratorBox()

    /// Holds the one iterator over `outputs` (an AsyncStream allows a single consumer).
    private actor IteratorBox {
        var iterator: AsyncStream<Data>.AsyncIterator?
        func next(from stream: AsyncStream<Data>) async -> Data? {
            var current = iterator ?? stream.makeAsyncIterator()
            let line = await current.next(isolation: self)
            iterator = current
            return line
        }
    }

    init(registry: ToolRegistry = MCPLaunch.registry, context: any ToolContext) {
        let (inputStream, input) = AsyncStream.makeStream(of: Data.self)
        let (outputs, output) = AsyncStream.makeStream(of: Data.self)
        self.input = input
        self.outputs = outputs
        let server = MCPServer(registry: registry, context: context)
        run = Task {
            await server.run(input: inputStream) { line in output.yield(line) }
            output.finish()
        }
    }

    func send(_ line: String) {
        input.yield(Data(line.utf8))
    }

    /// The next line written, decoded; nil once the server ended.
    func next() async -> JSONValue? {
        guard let line = await iterator.next(from: outputs) else { return nil }
        #expect(!line.contains(0x0A), "an output line holds a raw newline")
        #expect(line.last != 0x0A, "the server's output callback gets the line without its newline")
        return try? JSONValue.decode(line)
    }

    /// Sends a request and returns its response.
    func call(id: Int, method: String, params: String? = nil) async -> JSONValue? {
        let paramsPart = params.map { #", "params": \#($0)"# } ?? ""
        send(#"{"jsonrpc": "2.0", "id": \#(id), "method": "\#(method)"\#(paramsPart)}"#)
        return await next()
    }

    /// `tools/call` of `name` with `arguments` (JSON text).
    func callTool(id: Int, _ name: String, arguments: String = "{}") async -> (text: String?, isError: Bool?) {
        let result = await callToolResult(id: id, name, arguments: arguments)
        let text = result?["content"]?.arrayValue?.first?["text"]?.stringValue
        return (text, result?["isError"]?.boolValue)
    }

    /// `tools/call`'s whole `result` object.
    func callToolResult(id: Int, _ name: String, arguments: String = "{}") async -> JSONValue? {
        await call(id: id, method: "tools/call", params: #"{"name": "\#(name)", "arguments": \#(arguments)}"#)?["result"]
    }

    func finish() async {
        input.finish()
        await run.value
    }
}
