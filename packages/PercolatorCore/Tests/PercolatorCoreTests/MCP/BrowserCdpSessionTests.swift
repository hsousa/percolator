import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `DaemonSession`'s browser page calls (#318) against an in-process daemon with a `BrowserService` over `FakeBrowserHost`:
/// answers, the tab-state cache, the resend rules after a lost connection, the daemon's takeover refusal.
@Suite(.timeLimit(.minutes(1))) struct BrowserCdpSessionTests {
    typealias Rig = ToolConnectionTests.Rig
    static let answer = #"{"result":{"result":{"type":"number","value":2}}}"#

    struct Setup {
        let rig: Rig
        let fake: FakeBrowserHost
        let token: String
        let tab: BrowserTabID
    }

    static func setup(reply: String = answer) async throws -> Setup {
        let fake = FakeBrowserHost()
        fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": reply])
        let rig = try await ToolConnectionTests.rig(browserHost: fake, agentPacing: .zero)
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let opener = DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id)
        let tab = try await opener.openBrowser(url: "https://example.com/", path: nil, region: nil).id
        return Setup(rig: rig, fake: fake, token: token, tab: tab)
    }

    /// Runs `body` on a fresh setup and always awaits its teardown (also when `body` throws).
    static func withSetup(reply: String = answer, _ body: (Setup) async throws -> Void) async throws {
        let s = try await setup(reply: reply)
        do {
            try await body(s)
        } catch {
            await s.rig.teardown()
            throw error
        }
        await s.rig.teardown()
    }

    static func faulty(_ setup: Setup, faults: BrowserToolsTests.Faults) -> DaemonSession {
        DaemonSession(sessionID: setup.rig.mine.id) {
            faults.connected()
            let base = try await SocketTransport.connect(unixPath: setup.rig.socket.path)
            return try await DaemonClient.connect(
                transport: BrowserToolsTests.FaultyTransport(base: base, faults: faults), clientKind: .tool, token: setup.token)
        }
    }

    /// Polls `condition` until the test's time limit (`waitFor`): waits on the daemon's asynchronous events, never on time logic.
    static func eventually(_ condition: () async throws -> Bool) async rethrows -> Bool {
        try await waitFor(condition)
    }

    static let evaluate: JSONValue = .object(["expression": .string("1+1"), "returnByValue": .bool(true)])

    @Test func aCallAnswersAndTheListShowsTheTabAgentDriven() async throws {
        try await Self.withSetup { s in
            let session = DaemonSession(socket: s.rig.socket, token: s.token, sessionID: s.rig.mine.id)
            let answer = try await session.browserCDP(tab: s.tab, method: "Runtime.evaluate", params: Self.evaluate, resend: true)
            #expect(answer == BrowserCdpResult(result: .object(["result": .object(["type": .string("number"), "value": .number(2)])])))
            #expect(s.fake.requests(op: BrowserHostOp.cdp).count == 1)
            #expect(try await Self.eventually { try await session.browserTabs().first?.agentActive == true }, "browser.tabState reaches the cache")
            let harness = MCPHarness(context: session)
            #expect(await harness.callTool(id: 1, "browser_list").text == "browser:\(s.tab.local) https://example.com/ [agent]")
            await harness.finish()
        }
    }

    /// #1680: every tool on a tab the person holds: those that read answer, those that act say who has it.
    @Test func onAHeldTabTheReadingToolsWorkAndTheOthersSayWhoHasIt() async throws {
        try await Self.withSetup(reply: #"{"result":{"result":{"type":"boolean","value":true}}}"#) { s in
            let session = DaemonSession(socket: s.rig.socket, token: s.token, sessionID: s.rig.mine.id)
            let harness = MCPHarness(context: session)
            #expect(await s.rig.handler.handle(.browserSetHeld(BrowserSetHeldParams(tabID: s.tab, held: true))) == .accepted)
            let listed = try await Self.eventually { try await session.browserTabs().first?.held == true }
            #expect(listed)
            #expect(await harness.callTool(id: 50, "browser_list").text == "browser:\(s.tab.local) https://example.com/ [held by the person]")
            let tab = "browser:\(s.tab.local)"
            for (id, call) in [("browser_snapshot", #"{"tab":"\#(tab)"}"#), ("browser_wait_for", #"{"tab":"\#(tab)","text":"a"}"#),
                               ("browser_wait_for", #"{"tab":"\#(tab)","load":true}"#), ("browser_wait_for", #"{"tab":"\#(tab)","ref":"e1"}"#)].enumerated() {
                let answer = await harness.callTool(id: id, call.0, arguments: call.1)
                #expect(answer.isError != true, "\(call.0): \(answer.text ?? "")")
            }
            let sent = s.fake.requests(op: BrowserHostOp.cdp).count
            for (id, call) in [("browser_click", #","ref":"e1""#), ("browser_type", #","ref":"e1","text":"a""#), ("browser_press_key", #","key":"Enter""#),
                               ("browser_scroll", #","dy":10"#), ("browser_scroll", #","ref":"e1""#), ("browser_navigate", #","url":"https://b.test/""#),
                               ("browser_back", ""), ("browser_forward", ""), ("browser_reload", "")].enumerated() {
                let answer = await harness.callTool(id: 100 + id, call.0, arguments: #"{"tab":"\#(tab)"\#(call.1)}"#)
                #expect(answer.isError == true && answer.text?.contains("Hand Back") == true, "\(call.0): \(answer.text ?? "")")
            }
            #expect(s.fake.requests(op: BrowserHostOp.cdp).count == sent)
            await harness.finish()
        }
    }

    @Test func aTakeoverClearsTheAgentMarkInTheCachedList() async throws {
        try await Self.withSetup { s in
            let session = DaemonSession(socket: s.rig.socket, token: s.token, sessionID: s.rig.mine.id)
            _ = try await session.browserCDP(tab: s.tab, method: "Runtime.evaluate", params: Self.evaluate, resend: true)
            #expect(try await Self.eventually { try await session.browserTabs().first?.agentActive == true })
            #expect(await s.rig.handler.handle(.browserControl(BrowserTabTarget(tabID: s.tab))) == .accepted)
            #expect(try await Self.eventually { try await session.browserTabs().first?.agentActive != true }, "stale mark replaced")
        }
    }

    @Test func aStateForAnUnlistedTabIsIgnored() async throws {
        try await Self.withSetup { s in
            let session = DaemonSession(socket: s.rig.socket, token: s.token, sessionID: s.rig.mine.id)
            let before = try await session.browserTabs()
            #expect(before.map(\.id) == [s.tab])
            // A real `browser.tabState` for a tab the session doesn't list, then one for the listed tab as a marker:
            // events apply in order, so once the marker shows the unlisted one has been seen too.
            let ghost = BrowserTab(id: BrowserTabID(host: s.tab.host, local: "ghost"), url: "https://ghost.test/")
            _ = s.rig.f.hub.publish(.browserTabState(BrowserTabState(sessionID: s.rig.mine.id, tab: ghost)))
            let marker = BrowserTab(id: s.tab, url: "https://marker.test/")
            _ = s.rig.f.hub.publish(.browserTabState(BrowserTabState(sessionID: s.rig.mine.id, tab: marker)))
            let marked = try await Self.eventually { try await session.browserTabs().first?.url == "https://marker.test/" }
            #expect(marked)
            let after = try await session.browserTabs()
            #expect(after.map(\.id) == [s.tab], "the unlisted tab never entered the cache")
        }
    }

    @Test func aCallOnAnUnknownTabIsTheDaemonsRefusal() async throws {
        try await Self.withSetup { s in
            let session = DaemonSession(socket: s.rig.socket, token: s.token, sessionID: s.rig.mine.id)
            let unknown = BrowserTabID(host: s.tab.host, local: "nope")
            do {
                _ = try await session.browserCDP(tab: unknown, method: "Runtime.evaluate", params: Self.evaluate, resend: true)
                Issue.record("expected a refusal")
            } catch let error as ToolError {
                #expect(!error.message.isEmpty)
                #expect(!error.message.contains("connection to Percolator was lost"), "\(error.message)")
            }
            #expect(s.fake.requests(op: BrowserHostOp.cdp).isEmpty)
        }
    }

    @Test func withoutAConnectionACallFails() async {
        let context = MCPLaunch.context(environment: [:])
        await #expect(throws: ToolError.self) {
            try await context.browserCDP(
                tab: BrowserTabID(host: FakeToolContext.host, local: "b1"), method: "Runtime.evaluate", params: nil, resend: true, reads: true)
        }
    }

    @Test func aLostInputCallIsNotSentAgain() async throws {
        try await Self.withSetup { s in
            let faults = BrowserToolsTests.Faults(failures: 1, forwardsFirst: true)
            let session = Self.faulty(s, faults: faults)
            do {
                _ = try await session.browserCDP(tab: s.tab, method: "Input.insertText", params: .object(["text": .string("a")]), resend: false)
                Issue.record("expected the lost-input error")
            } catch let error as ToolError {
                #expect(error.message.contains("while sending the typing"), "\(error.message)")
                #expect(error.message.contains("reached the page"), "\(error.message)")
                #expect(error.message.contains("browser_snapshot or browser_screenshot"), "\(error.message)")
            }
            #expect(faults.forwardedCount == 1)
            #expect(faults.connectionCount == 1, "never reconnected to send it again")
        }
    }

    /// A lost, never-resent call names what it was in the error (`cdpWhat`).
    @Test(arguments: [
        ("Input.dispatchMouseEvent", "the mouse event"), ("Input.dispatchKeyEvent", "the key press"),
        ("Input.insertText", "the typing"), ("Runtime.evaluate", "the page script"), ("Runtime.callFunctionOn", "the page script"),
        ("Page.getLayoutMetrics", "the Page.getLayoutMetrics call"),
    ])
    func aLostCallNamesWhatItWas(method: String, what: String) async throws {
        try await Self.withSetup { s in
            let faults = BrowserToolsTests.Faults(failures: 1, forwardsFirst: true)
            let session = Self.faulty(s, faults: faults)
            do {
                _ = try await session.browserCDP(tab: s.tab, method: method, params: Self.evaluate, resend: false)
                Issue.record("expected the lost-input error")
            } catch let error as ToolError {
                #expect(error.message.contains("while sending \(what) ("), "\(error.message)")
            }
        }
    }

    /// The answer to the first send is lost on its way back (the page did get the read): the read is sent again once, on a
    /// second connection, and that answer is the result. So the page saw it twice at most, never a third time. The
    /// transport fails the send only once the original's answer came back (#615), so the page has the original by then;
    /// the daemon reading it after the resend is `aLostReadReachingTheDaemonLateIsStillSeenTwiceAtMost` (#571).
    @Test func aLostReadIsResentOnce() async throws {
        try await Self.withSetup { s in
            let faults = BrowserToolsTests.Faults(failures: 1, forwardsFirst: true)
            let session = Self.faulty(s, faults: faults)
            let answer = try await session.browserCDP(tab: s.tab, method: "Runtime.evaluate", params: Self.evaluate, resend: true)
            #expect(answer.result != nil)
            #expect(faults.connectionCount == 2, "the dropped answer didn't count: sent again on a new connection")
            #expect(faults.forwardedCount == 1, "the lost send reached the daemon")
            #expect(s.fake.requests(op: BrowserHostOp.cdp).count == 2, "the original and one resend, no more")
        }
    }

    /// #571: the daemon reads the lost send only after the resend has been answered (a loaded run): the answer comes with
    /// the page having seen the read once, the late original makes it twice, and nothing makes it a third time.
    @Test func aLostReadReachingTheDaemonLateIsStillSeenTwiceAtMost() async throws {
        try await Self.withSetup { s in
            let faults = BrowserToolsTests.Faults(failures: 1, forwardsFirst: true, holdsLost: true)
            let session = Self.faulty(s, faults: faults)
            let answer = try await session.browserCDP(tab: s.tab, method: "Runtime.evaluate", params: Self.evaluate, resend: true)
            #expect(answer.result != nil)
            #expect(faults.connectionCount == 2)
            #expect(s.fake.requests(op: BrowserHostOp.cdp).count == 1, "the resend answered before the original was read")
            try await faults.releaseHeld()
            #expect(await Self.eventually { s.fake.requests(op: BrowserHostOp.cdp).count >= 2 }, "the late original reaches the page")
            #expect(s.fake.requests(op: BrowserHostOp.cdp).count == 2, "no third send")
            #expect(faults.connectionCount == 2)
        }
    }

    /// The first send never reaches the daemon: the page gets the read exactly once, from the second connection.
    @Test func aReadLostBeforeTheDaemonReachesThePageOnceFromTheSecondConnection() async throws {
        try await Self.withSetup { s in
            let faults = BrowserToolsTests.Faults(failures: 1, forwardsFirst: false)
            let session = Self.faulty(s, faults: faults)
            let answer = try await session.browserCDP(tab: s.tab, method: "Runtime.evaluate", params: Self.evaluate, resend: true)
            #expect(answer.result != nil)
            #expect(faults.connectionCount == 2)
            #expect(faults.forwardedCount == 0)
            #expect(s.fake.requests(op: BrowserHostOp.cdp).count == 1, "the page saw the read once")
        }
    }

    @Test func navigationAndHistoryAreNotSentAgain() async throws {
        try await Self.withSetup { s in
            for (index, call) in ["navigate", "back"].enumerated() {
                let faults = BrowserToolsTests.Faults(failures: 1, forwardsFirst: true)
                let session = Self.faulty(s, faults: faults)
                do {
                    if index == 0 {
                        try await session.navigateBrowser(tab: s.tab, url: "https://example.org/")
                    } else {
                        try await session.browserHistory(tab: s.tab, step: .back)
                    }
                    Issue.record("expected the lost-input error for \(call)")
                } catch let error as ToolError {
                    #expect(error.message.contains(index == 0 ? "the navigation" : "going back"), "\(error.message)")
                }
                #expect(faults.connectionCount == 1, "\(call)")
            }
        }
    }

    @Test func theNextCallAfterATakeoverIsTheDaemonsRefusal() async throws {
        try await Self.withSetup { s in
            let session = DaemonSession(socket: s.rig.socket, token: s.token, sessionID: s.rig.mine.id)
            _ = try await session.browserCDP(tab: s.tab, method: "Runtime.evaluate", params: Self.evaluate, resend: true)
            #expect(await s.rig.handler.handle(.browserControl(BrowserTabTarget(tabID: s.tab))) == .accepted)
            do {
                _ = try await session.browserCDP(tab: s.tab, method: "Runtime.evaluate", params: Self.evaluate, resend: true)
                Issue.record("expected browserTaken")
            } catch let error as ToolError {
                #expect(error.message.contains("tab was taken over, re-read the page"), "\(error.message)")
            }
            #expect(s.fake.requests(op: BrowserHostOp.cdp).count == 1)
            _ = try await session.browserCDP(tab: s.tab, method: "Runtime.evaluate", params: Self.evaluate, resend: true)
            #expect(s.fake.requests(op: BrowserHostOp.cdp).count == 2)
        }
    }

    static let snapshotAnswer = #"{"result":{"result":{"type":"object","value":{"title":"Shop","url":"https://example.com/","lines":["button \"Pay\" [ref=e1]"],"omitted":0}}}}"#

    /// `percolator-mcp` itself, against the rig's daemon: a snapshot of the session's tab through browser.cdp.
    @Test func theExecutableReadsATabThroughTheDaemon() async throws {
        let executable = try #require(BrowserToolsTests.executable(), "percolator-mcp isn't built next to the test bundle")
        try await Self.withSetup(reply: Self.snapshotAnswer) { s in
            let requests = [
                #"{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}}"#,
                #"{"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "browser_snapshot", "arguments": {"tab": "\#(s.tab)"}}}"#,
            ]
            // Off the cooperative pool, ended by the time limit (#461).
            let result = try await TestProcess.run(executable, environment: [
                "PERCOLATOR_MCP_SOCKET": s.rig.socket.path, "PERCOLATOR_MCP_TOKEN": s.token, "PERCOLATOR_MCP_SESSION": "\(s.rig.mine.id)",
            ], input: Data((requests.joined(separator: "\n") + "\n").utf8))
            #expect(result.status == 0)
            let lines = result.output.split(separator: 0x0A).map { try? JSONValue.decode(Data($0)) }
            let text = lines.last??["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue
            #expect(lines.last??["result"]?["isError"] == .bool(false), "\(text ?? "")")
            #expect(text == "\(BrowserPage.untrustedLine)\nPage \"Shop\" at https://example.com/\nbutton \"Pay\" [ref=e1]")
            #expect(s.fake.requests(op: BrowserHostOp.cdp).count == 1)
        }
    }
}
