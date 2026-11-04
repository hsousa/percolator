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

    init(registry: ToolRegistry = .browser(), context: any ToolContext) {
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
        let response = await call(id: id, method: "tools/call", params: #"{"name": "\#(name)", "arguments": \#(arguments)}"#)
        let result = response?["result"]
        let text = result?["content"]?.arrayValue?.first?["text"]?.stringValue
        return (text, result?["isError"]?.boolValue)
    }

    func finish() async {
        input.finish()
        await run.value
    }
}
