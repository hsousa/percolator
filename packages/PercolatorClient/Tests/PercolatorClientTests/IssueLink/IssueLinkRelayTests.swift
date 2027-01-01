#if os(macOS)
import Foundation
import PercolatorProtocol
import Security
import Synchronization
import Testing
@testable import PercolatorClient

/// The helper a browser starts (#1709): what it lets through, and what it says while the app is closed.
@Suite(.timeLimit(.minutes(1))) struct IssueLinkRelayTests {
    static let address = "https://github.com/Acme/widgets/issues/42"
    static let item = WorkItemRecognizer.item(for: address)!

    /// What the extension was told, and the app's ends of the connections dialled (none queued: the app is closed).
    final class Rig: Sendable {
        let clock = ManualClock()
        private let told = Mutex<[IssueLinkReply]>([])
        private let apps = Mutex<[LoopbackTransport]>([])

        var replies: [IssueLinkReply] { told.withLock { $0 } }
        /// The app opens: the next dial reaches it.
        func open() -> LoopbackTransport {
            let (app, helper) = LoopbackTransport.pair()
            apps.withLock { $0.append(helper) }
            return app
        }

        @Sendable func dial() throws -> any FrameTransport {
            guard let next = apps.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw POSIXError(.ECONNREFUSED) }
            return next
        }

        func relay() -> IssueLinkRelay {
            IssueLinkRelay(browser: "helium", scheme: "percolator-dev", clock: clock, dial: dial, reply: { data in
                let reply = try? JSONDecoder().decode(IssueLinkReply.self, from: data)
                self.told.withLock { $0.append(reply ?? IssueLinkReply(id: -1)) }
            })
        }
    }

    static func ask(_ id: Int, _ url: String? = address) -> Data { IssueLinkRequest.ask(id: id, item: url.flatMap(IssueLinkRequest.issue)).data }
    static func frame(_ reply: IssueLinkReply) -> Frame { Frame(kind: .control, payload: reply.data) }
    static func requests(_ count: Int, at app: LoopbackTransport) async throws -> [IssueLinkRequest] {
        var found: [IssueLinkRequest] = []
        for try await frame in app.frames {
            found.append(try #require(IssueLinkRequest(frame.payload)))
            if found.count == count { break }
        }
        return found
    }

    @Test func whileTheAppIsClosedEveryTabIsToldOnceAndTheLinkOpensTheIssue() async {
        let rig = Rig(), relay = rig.relay()
        #expect(await relay.receive(Self.ask(1)))
        let run = Task { await relay.run() }
        await rig.clock.waitForSleepers()
        #expect(rig.replies == [.closed(id: 1, item: Self.item, scheme: "percolator-dev")])
        #expect(rig.replies.first?.state?.closed == true && rig.replies.first?.state?.session == nil)
        #expect(rig.replies.first?.link == "percolator-dev://issue?url=https://github.com/Acme/widgets/issues/42")
        // Another try changes nothing; a new tab is told at once, one that left is not.
        rig.clock.advance(by: IssueLinkRelay.retry)
        await rig.clock.waitForSleepers()
        #expect(await relay.receive(Self.ask(2)))
        #expect(await relay.receive(Self.ask(2, nil)))
        #expect(rig.replies.map(\.id) == [1, 2])
        run.cancel()
        await run.value
    }

    @Test func theAppIsAskedWhenItOpensAndAfterItComesBack() async throws {
        let rig = Rig(), relay = rig.relay()
        #expect(await relay.receive(Data(#"{"hello":"27.1 (a)","browser":"chrome"}"#.utf8)))
        #expect(await relay.receive(Self.ask(7)))
        let run = Task { await relay.run() }
        await rig.clock.waitForSleepers()
        for _ in 0..<2 {
            let app = rig.open()
            rig.clock.advance(by: IssueLinkRelay.retry)
            // The browser is the one that started the helper, whatever the extension says.
            #expect(try await Self.requests(2, at: app) == [.hello(version: "27.1 (a)", browser: "helium"), .ask(id: 7, item: Self.item)])
            try await app.send(Self.frame(IssueLinkReply(welcome: true)))
            let answer = IssueLinkReply(id: 7, state: IssueSection(Self.item, in: nil, among: []), link: "percolator-dev://issue")
            let before = rig.replies.count
            try await app.send(Self.frame(IssueLinkReply(id: 99, state: answer.state)))
            try await app.send(Self.frame(answer))
            #expect(await waitFor { rig.replies.count > before })
            #expect(rig.replies.last == answer, "never one about a tab that didn't ask")
            // The extension was reloaded while the app is open.
            #expect(await relay.receive(Data(#"{"hello":"27.1 (a)"}"#.utf8)))
            #expect(try await Self.requests(1, at: app) == [.hello(version: "27.1 (a)", browser: "helium")])
            app.cancel()
            await rig.clock.waitForSleepers()
            #expect(rig.replies.last?.state?.closed == true, "the app quit")
        }
        run.cancel()
        await run.value
    }

    /// An updated app refuses the old helper: it ends, and the browser starts the new one.
    @Test func aRefusedHelperEnds() async {
        let rig = Rig(), relay = rig.relay()
        rig.open().cancel()
        await relay.run()
        #expect(rig.replies.isEmpty)
    }

    /// Turned off in Settings: it ends, and never says the app is closed.
    @Test func aHelperWhoseBrowserWasTurnedOffEnds() async throws {
        let rig = Rig(), relay = rig.relay()
        let app = rig.open()
        try await app.send(Self.frame(IssueLinkReply(welcome: true)))
        try await app.send(Self.frame(IssueLinkReply(welcome: false)))
        app.cancel()
        #expect(await relay.receive(Self.ask(1)))
        await relay.run()
        #expect(rig.replies.isEmpty)
    }

    @Test func aProcessIsFoundByThePathItWasStartedFrom() throws {
        let path = try #require(CodeSignature.launchPath(of: getpid()))
        #expect(URL(filePath: path).lastPathComponent == Bundle.main.executableURL?.lastPathComponent)
        #expect(CodeSignature.launchPath(of: -1) == nil)
    }

    @Test(arguments: [
        "", "{}", "[]", "nonsense", #"{"id":0,"url":"x"}"#, #"{"id":-1}"#, #"{"id":1.5}"#, #"{"id":99999999999}"#, #"{"hello":"1","id":1}"#,
        #"{"hello":"\#(String(repeating: "v", count: 101))"}"#, #"{"action":"start","url":"https://github.com/a/b/issues/1"}"#,
    ])
    func anythingButAQuestionEndsTheHelper(_ message: String) async {
        #expect(await !Rig().relay().receive(Data(message.utf8)))
    }

    @Test(arguments: ["https://github.com/a/b/pull/1", "https://gitlab.com/a/b/-/issues/1", "file:///etc/passwd", "x"])
    func anAddressThatIsNoGitHubIssueAsksForNothing(_ url: String) {
        #expect(IssueLinkRequest(Data(#"{"id":1,"url":"\#(url)"}"#.utf8)) == .ask(id: 1, item: nil))
    }

    // MARK: Who may start it

    @Test func onlyAKnownBrowserWithOurExtensionMayUseIt() {
        let flavor = ExtensionFlavor.debug
        let arc = ChromiumBrowser.all.first { $0.id == "arc" }
        #expect(IssueLinkHelper.browser(arguments: ["h", flavor.origin], flavor: flavor) { $0 == arc?.requirement } == arc)
        #expect(IssueLinkHelper.browser(arguments: ["h", flavor.origin], flavor: flavor) { _ in false } == nil)
        for other in [["h"], ["h", ExtensionFlavor.release.origin], ["h", "x", flavor.origin], ["h", flavor.origin + "x"]] {
            #expect(IssueLinkHelper.browser(arguments: other, flavor: flavor) { _ in true } == nil, "\(other)")
        }
    }

    @Test func theRequirementsParseAndThisTestRunnerMeetsNone() {
        for browser in ChromiumBrowser.all {
            var requirement: SecRequirement?
            #expect(SecRequirementCreateWithString(browser.requirement as CFString, [], &requirement) == errSecSuccess, "\(browser.name)")
            #expect(!CodeSignature.program(of: getpid(), satisfies: browser.requirement))
        }
        #expect(CodeSignature.program(of: 1, satisfies: "anchor apple"), "launchd")
    }

    // MARK: Framing

    @Test func messagesSurviveAnySplit() throws {
        let messages = [Data("{}".utf8), Data(), Data(String(repeating: "é", count: 300).utf8)]
        let bytes = messages.reduce(Data()) { $0 + NativeMessageDecoder.encode($1) }
        #expect(bytes.prefix(6) == Data([2, 0, 0, 0]) + Data("{}".utf8))
        for size in [1, 3, 7, bytes.count] {
            var decoder = NativeMessageDecoder()
            var found: [Data] = []
            for start in stride(from: 0, to: bytes.count, by: size) {
                found += try decoder.append(Data(bytes[start..<min(start + size, bytes.count)]))
            }
            #expect(found == messages, "\(size) at a time")
        }
    }

    @Test func anOverlongMessageEndsTheHelperBeforeItIsRead() async {
        let length = withUnsafeBytes(of: UInt32(NativeMessageDecoder.maxLength + 1).littleEndian) { Data($0) }
        let (input, feed) = AsyncStream.makeStream(of: Data.self)
        feed.yield(length)
        #expect(await IssueLinkHelper.read(input, into: Rig().relay()) == 1)
        let (ended, end) = AsyncStream.makeStream(of: Data.self)
        end.finish()
        #expect(await IssueLinkHelper.read(ended, into: Rig().relay()) == 0, "the browser closed it")
    }
}

/// The app's socket (#1709): who may connect.
@Suite(.timeLimit(.minutes(1))) struct IssueLinkListenerTests {
    /// Short: a Unix socket's path is at most 103 bytes.
    static func socket() -> URL { URL(filePath: "/tmp/pil-\(UUID().uuidString.prefix(8))/l.sock") }

    @Test func anAllowedPeerIsHandedOnAndARefusedOneIsClosed() async throws {
        let socket = Self.socket()
        defer { try? FileManager.default.removeItem(at: socket.deletingLastPathComponent()) }
        let allowed = Mutex(true)
        let (accepted, feed) = AsyncStream.makeStream(of: (any FrameTransport).self)
        let listener = try IssueLinkListener(socket: socket, allows: { _ in allowed.withLock { $0 } }, accepted: { feed.yield($0) })
        #expect(try FileManager.default.attributesOfItem(atPath: socket.path)[.posixPermissions] as? Int == 0o600)
        let client = try await SocketTransport.connect(unixPath: socket.path)
        var connections = accepted.makeAsyncIterator()
        let first = await connections.next()
        let server = try #require(first)
        try await server.start()
        try await client.send(Frame(kind: .control, payload: Data("hi".utf8)))
        var frames = server.frames.makeAsyncIterator()
        let heard = try await frames.next()
        #expect(heard?.payload == Data("hi".utf8))
        allowed.withLock { $0 = false }
        let refused = try await SocketTransport.connect(unixPath: socket.path)
        var nothing = refused.frames.makeAsyncIterator()
        let end = try await nothing.next()
        #expect(end == nil)
        // The newest copy of the app answers, and the older one leaves its socket alone when it quits.
        let newer = try IssueLinkListener(socket: socket, allows: { _ in true }, accepted: { _ in })
        listener.cancel()
        #expect(FileManager.default.fileExists(atPath: socket.path))
        newer.cancel()
        #expect(!FileManager.default.fileExists(atPath: socket.path))
        client.cancel()
        server.cancel()
    }

    @Test func thePeerIsCheckedByItsSignature() async throws {
        let socket = Self.socket()
        defer { try? FileManager.default.removeItem(at: socket.deletingLastPathComponent()) }
        let me = try #require(Bundle.main.executableURL)
        let verdicts = Mutex<[Bool]>([])
        let listener = try IssueLinkListener(socket: socket, allows: { fd in
            let verdict = [CodeSignature.peer(of: fd, isProgramAt: me), CodeSignature.peer(of: fd, isProgramAt: URL(filePath: "/bin/ls"))]
            verdicts.withLock { $0 = verdict }
            return false
        }, accepted: { _ in })
        let client = try await SocketTransport.connect(unixPath: socket.path)
        #expect(await waitFor { verdicts.withLock { !$0.isEmpty } })
        #expect(verdicts.withLock { $0 } == [true, false])
        client.cancel()
        listener.cancel()
    }

    @Test func aPathTooLongForASocketIsRefused() {
        let long = URL(filePath: "/tmp/" + String(repeating: "a", count: 120))
        #expect(throws: FramedConnectionError.self) { try IssueLinkListener(socket: long, allows: { _ in true }, accepted: { _ in }) }
    }
}
#endif
