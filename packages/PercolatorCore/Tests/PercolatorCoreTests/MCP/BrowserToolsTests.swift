import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// The browser tools end to end (#258): `MCPServer` + `DaemonSession` against an in-process daemon (the
/// `ToolConnectionTests` rig), and the `percolator-mcp` executable itself.
@Suite(.timeLimit(.minutes(1))) struct BrowserToolsTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func harness(_ rig: Rig, token: String, session: SessionID) -> MCPHarness {
        MCPHarness(context: DaemonSession(socket: rig.socket, token: token, sessionID: session))
    }

    @Test(.timeLimit(.minutes(1)))
    func openListAndCloseATab() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let harness = Self.harness(rig, token: token, session: rig.mine.id)
        let opened = await harness.callTool(id: 1, "browser_open", arguments: #"{"url": "https://example.com/", "region": "main"}"#)
        #expect(opened.isError == false, "\(opened.text ?? "")")
        let tabs = try #require(await rig.f.store.session(rig.mine.id)?.browserTabs)
        let tab = try #require(tabs.first)
        #expect(tabs.count == 1)
        #expect(opened.text?.components(separatedBy: "\n").first == "Opened browser:\(tab.id.local) https://example.com/", "\(opened.text ?? "")")
        #expect(await rig.f.store.session(rig.mine.id)?.layout?.region(of: .browser(tab.id)) == .main)

        let listed = await harness.callTool(id: 2, "browser_list")
        #expect(listed.text == "browser:\(tab.id.local) https://example.com/")

        let closed = await harness.callTool(id: 3, "workspace_close", arguments: #"{"tab": "browser:\#(tab.id.local)"}"#)
        #expect(closed.text == "Closed browser:\(tab.id.local).")
        #expect(closed.isError == false)
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs?.isEmpty ?? true)
        #expect(await harness.callTool(id: 4, "browser_list").text == "No browser tabs are open in this session.")
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["file://server/share/x.html", "javascript:alert(1)", "ftp://example.com/"])
    func nonWebAddressesAreToolErrorsWithTheDaemonsMessage(url: String) async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let harness = Self.harness(rig, token: token, session: rig.mine.id)
        let result = await harness.callTool(id: 1, "browser_open", arguments: #"{"url": "\#(url)"}"#)
        #expect(result.isError == true)
        #expect(result.text == "Only http, https and local file addresses open in a browser tab")
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs == nil)
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func closingAnUnknownTabIsAToolError() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let harness = Self.harness(rig, token: token, session: rig.mine.id)
        let result = await harness.callTool(id: 1, "workspace_close", arguments: #"{"tab": "browser:\#(ManagerFixture.host.rawValue):nope"}"#)
        #expect(result.isError == true)
        #expect(!(result.text ?? "").isEmpty)
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func anotherSessionsTokenCannotTouchThisSession() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let othersToken = await rig.tokens.mint(scope: try rig.scope(of: rig.other))
        let harness = Self.harness(rig, token: othersToken, session: rig.mine.id)
        let result = await harness.callTool(id: 1, "browser_open", arguments: #"{"url": "https://example.com/"}"#)
        #expect(result.isError == true)
        #expect(result.text?.contains("not allowed for this tool") == true, "\(result.text ?? "")")
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs == nil)
        #expect(await harness.callTool(id: 2, "browser_list").text == "No browser tabs are open in this session.")
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRejectedTokenIsAToolErrorAndTheServerStaysUp() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = Self.harness(rig, token: "not-a-token", session: rig.mine.id)
        for id in 1...2 {
            let result = await harness.callTool(id: id, "browser_open", arguments: #"{"url": "https://example.com/"}"#)
            #expect(result.isError == true)
            #expect(result.text?.contains("token rejected") == true, "\(result.text ?? "")")
        }
        #expect(await harness.call(id: 3, method: "ping")?["result"] == .object([:]))
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnreachableDaemonIsAToolErrorAndTheServerStaysUp() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let session = SessionID(host: ManagerFixture.host, local: "s")
        let harness = MCPHarness(context: DaemonSession(socket: temp.url.appending(path: "missing.sock"), token: "t", sessionID: session))
        for (id, tool) in [(1, "browser_list"), (2, "browser_open"), (3, "workspace_close")] {
            let arguments = tool == "browser_open" ? #"{"url": "https://example.com/"}"# : tool == "workspace_close" ? #"{"tab": "browser:a"}"# : "{}"
            let result = await harness.callTool(id: id, tool, arguments: arguments)
            #expect(result.isError == true)
            #expect(result.text?.contains("daemon unreachable") == true, "\(result.text ?? "")")
        }
        #expect(await harness.call(id: 4, method: "ping")?["result"] == .object([:]))
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDroppedConnectionIsReopenedOnce() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        let session = DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id)
        #expect(try await session.browserTabs().isEmpty)
        await session.dropConnection()
        let tab = try await session.openBrowser(url: "https://example.com/", path: nil, region: nil)
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs?.map(\.id) == [tab.id])
    }

    // MARK: one shared connect

    /// Counts connects and holds each until `open()`.
    actor ConnectGate {
        private(set) var connects = 0
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func enter() async {
            connects += 1
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func open() {
            isOpen = true
            let pending = waiters
            waiters = []
            pending.forEach { $0.resume() }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentCallsShareOneConnect() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let gate = ConnectGate()
        let socket = rig.socket
        let session = DaemonSession(sessionID: rig.mine.id) {
            await gate.enter()
            return try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
        }
        async let first = session.browserTabs()
        async let second = session.browserTabs()
        do {
            while await gate.connects == 0 { try await Task.sleep(for: .milliseconds(5)) }
            // Both callers are parked on the one connect (a second connector call would have counted by now).
            try await Task.sleep(for: .milliseconds(100))
        } catch {
            // A time limit cancels this task, not DaemonSession's unstructured connect: left shut, the gate would keep
            // the implicit await of `first`/`second` waiting forever.
            await gate.open()
            throw error
        }
        #expect(await gate.connects == 1)
        await gate.open()
        _ = try await (first, second)
        #expect(await gate.connects == 1)
    }

    // MARK: the resend after a lost request

    /// A transport that fails the next `failures` requests after the hello (first send of each connection); with
    /// `forwardsFirst` the frame still reaches the daemon and the send fails only once its answer has come back (and been
    /// dropped): an answer lost on the way back, with the daemon having acted on the request (#615: a send that failed at
    /// once closed the connection before a loaded daemon had read the frame). `holdsLost` (with `forwardsFirst`) keeps
    /// that frame and its connection open until `releaseHeld()`: the daemon reads it only after the resend (#571).
    final class Faults: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: Int
        let forwardsFirst: Bool
        let holdsLost: Bool
        private var forwarded = 0
        private var connections = 0
        private var held: (frame: Frame, base: SocketTransport)?
        init(failures: Int, forwardsFirst: Bool = false, holdsLost: Bool = false) {
            remaining = failures
            self.forwardsFirst = forwardsFirst
            self.holdsLost = holdsLost
        }
        var forwardedCount: Int { lock.withLock { forwarded } }
        var connectionCount: Int { lock.withLock { connections } }
        func connected() { lock.withLock { connections += 1 } }
        func shouldFail() -> Bool {
            lock.withLock {
                guard remaining > 0 else { return false }
                remaining -= 1
                if forwardsFirst { forwarded += 1 }
                return true
            }
        }
        func hold(_ frame: Frame, on base: SocketTransport) { lock.withLock { held = (frame, base) } }
        /// The client's cancel of a connection whose lost frame is held waits for `releaseHeld()`.
        func isHolding(_ base: SocketTransport) -> Bool { lock.withLock { held?.base === base } }
        /// Sends the held frame to the daemon, then ends its connection.
        func releaseHeld() async throws {
            guard let (frame, base) = lock.withLock({ () -> (Frame, SocketTransport)? in
                defer { held = nil }
                return held
            }) else { return }
            try await base.send(frame)
            base.cancel()
        }
    }

    /// The receiving side of a connection a test loses: after `lose()` nothing the daemon sends reaches the client. A
    /// lost connection delivers no answer; without this, the answer to a forwarded frame could reach the client before
    /// the send's error did and the "lost" call succeeded (#615).
    final class LossyFrames: @unchecked Sendable {
        private let lock = NSLock()
        private var lost = false
        private var dropped = 0
        let frames: AsyncThrowingStream<Frame, any Error>

        init(base: SocketTransport) {
            let (stream, continuation) = AsyncThrowingStream.makeStream(of: Frame.self, throwing: (any Error).self)
            frames = stream
            let pump = Task { [weak self] in
                do {
                    for try await frame in base.frames where self?.drops(frame) != true { continuation.yield(frame) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in pump.cancel() }
        }

        func lose() { lock.withLock { lost = true } }
        /// Responses dropped since `lose()`.
        var droppedAnswers: Int { lock.withLock { dropped } }

        private func drops(_ frame: Frame) -> Bool {
            lock.withLock {
                guard lost else { return false }
                if case .response? = try? Envelope(frame: frame) { dropped += 1 }
                return true
            }
        }
    }

    struct FaultyTransport: FrameTransport {
        let base: SocketTransport
        let faults: Faults
        let sends = Counter()
        private let lossy: LossyFrames
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func next() -> Int { lock.withLock { value += 1; return value } }
        }
        struct Lost: Error {}
        init(base: SocketTransport, faults: Faults) {
            self.base = base
            self.faults = faults
            lossy = LossyFrames(base: base)
        }
        var frames: AsyncThrowingStream<Frame, any Error> { lossy.frames }
        func start() async throws { try await base.start() }
        func cancel() { if !faults.isHolding(base) { base.cancel() } }
        func send(_ frame: Frame) async throws {
            if sends.next() > 1, faults.shouldFail() {
                // Lost before the frame goes out: its answer can't slip through.
                lossy.lose()
                if faults.forwardsFirst {
                    if faults.holdsLost {
                        faults.hold(frame, on: base)
                    } else {
                        try await base.send(frame)
                        _ = await waitFor { lossy.droppedAnswers >= 1 }
                    }
                }
                throw Lost()
            }
            try await base.send(frame)
        }
    }

    private static func faultySession(_ rig: Rig, token: String, faults: Faults) -> DaemonSession {
        DaemonSession(sessionID: rig.mine.id) {
            faults.connected()
            let base = try await SocketTransport.connect(unixPath: rig.socket.path)
            return try await DaemonClient.connect(transport: FaultyTransport(base: base, faults: faults), clientKind: .tool, token: token)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aLostRequestIsReconnectedAndResentOnce() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let faults = Faults(failures: 1)
        let harness = MCPHarness(context: Self.faultySession(rig, token: token, faults: faults))
        let opened = await harness.callTool(id: 1, "browser_open", arguments: #"{"url": "https://example.com/"}"#)
        #expect(opened.isError == false, "\(opened.text ?? "")")
        #expect(faults.connectionCount == 2)
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs?.count == 1)
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func twoLostRequestsAreAToolErrorAndTheSessionStaysUsable() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let faults = Faults(failures: 2)
        let harness = MCPHarness(context: Self.faultySession(rig, token: token, faults: faults))
        let failed = await harness.callTool(id: 1, "browser_open", arguments: #"{"url": "https://example.com/"}"#)
        #expect(failed.isError == true)
        #expect(failed.text?.hasPrefix("Percolator daemon unreachable: the connection was lost") == true, "\(failed.text ?? "")")
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs == nil)
        let again = await harness.callTool(id: 2, "browser_open", arguments: #"{"url": "https://example.com/"}"#)
        #expect(again.isError == false, "\(again.text ?? "")")
        #expect(await harness.call(id: 3, method: "ping")?["result"] == .object([:]))
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func resendingACloseWhoseAnswerWasLostIsSuccess() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let plain = Self.harness(rig, token: token, session: rig.mine.id)
        _ = await plain.callTool(id: 1, "browser_open", arguments: #"{"url": "https://example.com/"}"#)
        let tab = try #require(await rig.f.store.session(rig.mine.id)?.browserTabs?.first)
        await plain.finish()

        let faults = Faults(failures: 1, forwardsFirst: true)
        let harness = MCPHarness(context: Self.faultySession(rig, token: token, faults: faults))
        let closed = await harness.callTool(id: 1, "workspace_close", arguments: #"{"tab": "browser:\#(tab.id.local)"}"#)
        #expect(closed.isError == false, "\(closed.text ?? "")")
        #expect(closed.text?.hasPrefix("Closed browser:\(tab.id.local)") == true, "\(closed.text ?? "")")
        #expect(faults.forwardedCount == 1)
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs?.isEmpty ?? true)
        await harness.finish()
    }

    // MARK: the executable

    /// `percolator-mcp`, built next to the test bundle by `swift test` (like `percolator-pty-helper`).
    static func executable() -> URL? {
        BundledExecutable.locate("percolator-mcp")
    }

    @Test(.timeLimit(.minutes(1)))
    func theExecutableAnswersOnStdoutOnlyAndExitsAtEndOfInput() async throws {
        let executable = try #require(Self.executable(), "percolator-mcp isn't built next to the test bundle")
        let temp = try TempDir()
        defer { temp.remove() }
        let requests = [
            #"{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}}"#,
            #"{"jsonrpc": "2.0", "method": "notifications/initialized"}"#,
            #"{"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "browser_list"}}"#,
        ]
        // Off the cooperative pool, ended by the time limit (#461).
        let result = try await TestProcess.run(executable, environment: [
            "PERCOLATOR_MCP_SOCKET": temp.url.appending(path: "missing.sock").path,
            "PERCOLATOR_MCP_TOKEN": "t", "PERCOLATOR_MCP_SESSION": "mac:s",
        ], input: Data((requests.joined(separator: "\n") + "\n").utf8))
        #expect(result.status == 0)
        let lines = result.output.split(separator: 0x0A).map { try? JSONValue.decode(Data($0)) }
        #expect(lines.count == 2)
        #expect(lines.first??["result"]?["protocolVersion"] == .string("2025-06-18"))
        #expect(lines.last??["result"]?["isError"] == .bool(true))
        #expect(lines.last??["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("daemon unreachable") == true)
    }
}
