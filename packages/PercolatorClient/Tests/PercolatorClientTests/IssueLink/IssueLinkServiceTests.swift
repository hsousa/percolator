#if os(macOS)
import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

/// The app's answers to the issue extensions (#1709): every known host's sessions, kept current, and where their links lead.
@MainActor @Suite(.timeLimit(.minutes(1))) struct IssueLinkServiceTests {
    static let item = IssueLinkRelayTests.item

    static func session(_ name: String, host: String, at time: TimeInterval, status: SessionStatus = .idle, on item: WorkItem? = item) -> Session {
        var session = HostFixtures.session(name, host: host, status: status)
        session.workItem = item
        session.lastActivityAt = Date(timeIntervalSince1970: time)
        return session
    }

    @MainActor final class Rig {
        let harness = HostsStoreTests.Harness()
        let hosts: HostsStore
        let clock = ManualClock()
        let service: IssueLinkService
        let refs: [String: HostRef]
        private(set) var links: [String: ScriptedLink] = [:]
        let defaults = UserDefaults(suiteName: "issue-link-\(UUID().uuidString)")!

        init(_ names: [String], shipped: String? = "27.1 (new)") throws {
            let registry = harness.registry
            refs = try Dictionary(uniqueKeysWithValues: names.map { ($0, try registry.add(name: $0, url: HostFixtures.url($0)).ref) })
            hosts = HostsStore(local: nil, registry: registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
            service = IssueLinkService(hosts: hosts, scheme: "percolator-dev", shippedVersion: shipped, clock: clock, defaults: defaults)
        }

        /// Connects host `name`, whose daemon has `sessions`.
        func connect(_ name: String, _ sessions: [Session], projects: [Project]? = nil) async throws {
            let ref = try #require(refs[name])
            var welcome = HostFixtures.welcome(host: name, sessions: sessions)
            if let projects { welcome.snapshot.projects = projects }
            let link = ScriptedLink(welcome: welcome)
            links[name] = link
            guard case .remote(let id) = ref else { return }
            harness.box.connector(id).enqueue(link)
            let store = try #require(hosts.store(for: ref))
            store.start()
            #expect(await waitFor { if case .connected = store.connection { true } else { false } })
        }

        /// A helper connected as `browser`, its hello said.
        func helper(version: String = "27.1 (new)", browser: String = "helium") async throws -> (LoopbackTransport, Task<Void, Never>) {
            let (app, helper) = LoopbackTransport.pair()
            let serving = Task { await service.serve(app) }
            try await helper.send(Frame(kind: .control, payload: IssueLinkRequest.hello(version: version, browser: browser).data))
            return (helper, serving)
        }

        func finish() async {
            await hosts.stopAll()
            harness.cleanUp()
        }
    }

    /// The next answer about a tab.
    static func next(_ iterator: inout AsyncThrowingStream<Frame, any Error>.AsyncIterator) async throws -> IssueLinkReply {
        while true {
            guard let frame = try await iterator.next(isolation: #isolation) else { throw CancellationError() }
            let reply = try JSONDecoder().decode(IssueLinkReply.self, from: frame.payload)
            if reply.id != nil { return reply }
        }
    }

    @Test func theNewestSessionOfEveryHostIsShownAndFollowed() async throws {
        let rig = try Rig(["a", "b"])
        try await rig.connect("a", [Self.session("old", host: "a", at: 1)])
        try await rig.connect("b", [Self.session("new", host: "b", at: 9, status: .running), Self.session("other", host: "b", at: 99, on: nil)])
        let (helper, serving) = try await rig.helper()
        var answers = helper.frames.makeAsyncIterator()
        try await helper.send(Frame(kind: .control, payload: IssueLinkRelayTests.ask(3)))
        let first = try await Self.next(&answers)
        #expect(first.id == 3)
        #expect(first.state?.session == .init(name: "new", status: "Working", more: "1 more session"))
        #expect(first.state?.notice == nil)
        #expect(first.link == "percolator-dev://session?id=b:s-new")
        #expect(rig.service.connected == ["helium"])

        // The host drops: its session is still the issue's, so no second one is offered.
        rig.links["b"]?.drop()
        await rig.clock.waitForSleepers()
        rig.clock.advance(by: IssueLinkService.pause)
        let offline = try await Self.next(&answers)
        #expect(offline.state?.session?.status == "Not connected" && offline.state?.session?.name == "new")

        helper.cancel()
        await serving.value
        #expect(rig.service.connected.isEmpty)
        #expect(rig.service.seen["helium"]?.version == "27.1 (new)")
        let again = IssueLinkService(hosts: rig.hosts, scheme: "x", shippedVersion: nil, defaults: rig.defaults)
        #expect(again.seen.keys.sorted() == ["helium"], "kept across launches")
        await rig.finish()
    }

    @Test func withoutASessionTheLinkStartsOneAndAnOldExtensionSaysSo() async throws {
        let rig = try Rig(["a"])
        try await rig.connect("a", [Self.session("gone", host: "a", at: 1, status: .archived)])
        let (helper, serving) = try await rig.helper(version: "27.0 (old)")
        var answers = helper.frames.makeAsyncIterator()
        try await helper.send(Frame(kind: .control, payload: IssueLinkRelayTests.ask(1)))
        let reply = try await Self.next(&answers)
        #expect(reply.state?.session == nil && reply.state?.closed == nil)
        #expect(reply.state?.notice?.isEmpty == false)
        #expect(reply.link == "percolator-dev://issue?url=https://github.com/Acme/widgets/issues/42")
        helper.cancel()
        await serving.value
        await rig.finish()
    }

    /// Right after launch no session may only mean that its host hasn't answered yet.
    @Test func noSessionIsSaidOnlyOnceTheHostsAnswered() async throws {
        let rig = try Rig(["a", "b"])
        try await rig.connect("a", [Self.session("known", host: "a", at: 1)])
        #expect(!rig.hosts.linksSettled)
        let (helper, serving) = try await rig.helper()
        var answers = helper.frames.makeAsyncIterator()
        let other = "https://github.com/Acme/widgets/issues/43"
        try await helper.send(Frame(kind: .control, payload: IssueLinkRelayTests.ask(1, other)))
        try await helper.send(Frame(kind: .control, payload: IssueLinkRelayTests.ask(2)))
        #expect(try await Self.next(&answers).id == 2, "a session found needs no other host")
        try await rig.connect("b", [Self.session("late", host: "b", at: 1, on: WorkItemRecognizer.item(for: other))])
        await rig.clock.waitForSleepers()
        rig.clock.advance(by: IssueLinkService.pause)
        let late = try await Self.next(&answers)
        #expect(late.id == 1 && late.state?.session?.name == "late")
        // A Mac asleep isn't waited for.
        rig.links["b"]?.drop()
        let b = try #require(rig.refs["b"])
        let store = try #require(rig.hosts.store(for: b))
        #expect(await waitFor { if case .reconnecting = store.connection { true } else { false } })
        #expect(rig.hosts.linksSettled && !rig.hosts.hostsSettled)
        helper.cancel()
        await serving.value
        await rig.finish()
    }

    /// What isn't a question ends the connection, as does one from a browser we don't know.
    @Test(arguments: [#"{"layout":"apply"}"#, #"{"hello":"1","browser":"safari"}"#, #"{"hello":"1"}"#, "x"])
    func anythingElseEndsTheConnection(_ message: String) async throws {
        let rig = try Rig([])
        let (app, helper) = LoopbackTransport.pair()
        let serving = Task { await rig.service.serve(app) }
        try await helper.send(Frame(kind: .control, payload: Data(message.utf8)))
        await serving.value
        #expect(rig.service.seen.isEmpty)
        await rig.finish()
    }

    @Test func tooManyTabsEndTheConnection() async throws {
        let rig = try Rig([])
        let (helper, serving) = try await rig.helper()
        for tab in 1...IssueLinkService.maxAsks + 1 { try await helper.send(Frame(kind: .control, payload: IssueLinkRelayTests.ask(tab))) }
        await serving.value
        #expect(rig.service.connected.isEmpty)
        await rig.finish()
    }

    @Test func theShippedVersionIsReadFromTheExtension() throws {
        let folder = HostFixtures.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(IssueLinkService.version(ofExtensionAt: folder) == nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"version":"27.1","version_name":"27.1 (abc)"}"#.utf8).write(to: folder.appending(path: "manifest.json"))
        #expect(IssueLinkService.version(ofExtensionAt: folder) == "27.1 (abc)")
    }

    /// The helper's own relay over the real socket, whose peer check passes for this program only.
    @Test func aHelperIsAnsweredOverTheSocket() async throws {
        let rig = try Rig(["a"])
        try await rig.connect("a", [Self.session("one", host: "a", at: 1)])
        let socket = IssueLinkListenerTests.socket()
        defer { try? FileManager.default.removeItem(at: socket.deletingLastPathComponent()) }
        try rig.service.listen(socket: socket, helper: #require(Bundle.main.executableURL))
        let replies = Mutex<[IssueLinkReply]>([])
        let relay = IssueLinkRelay(
            browser: "helium", scheme: "percolator-dev", dial: { try await SocketTransport.connect(unixPath: socket.path) },
            reply: { data in if let reply = try? JSONDecoder().decode(IssueLinkReply.self, from: data) { replies.withLock { $0.append(reply) } } })
        #expect(await relay.receive(Data(#"{"hello":"27.1 (new)"}"#.utf8)))
        #expect(await relay.receive(IssueLinkRelayTests.ask(1)))
        let run = Task { await relay.run() }
        #expect(await waitFor { replies.withLock { $0.last?.state?.session?.name == "one" } })
        #expect(rig.service.connected == ["helium"])
        rig.service.stop()
        #expect(await waitFor { replies.withLock { $0.last?.state?.closed == true } }, "the app quit")
        run.cancel()
        await run.value
        await rig.finish()
    }

    // MARK: Safari (#1710)

    /// Its own socket, its own switch: the Chromium browsers' switches and versions say nothing about it, and nothing else may
    /// pose as it.
    @Test func safariIsAnsweredWhateverTheOtherBrowsersSwitchesSay() async throws {
        let rig = try Rig(["a"])
        rig.service.allowed = []
        try await rig.connect("a", [Self.session("one", host: "a", at: 1)])
        let (app, helper) = LoopbackTransport.pair()
        let serving = Task { await rig.service.serve(app, isSafari: true) }
        try await helper.send(Frame(kind: .control, payload: IssueLinkRequest.hello(version: "27.0", browser: "safari").data))
        try await helper.send(Frame(kind: .control, payload: IssueLinkRelayTests.ask(1)))
        var answers = helper.frames.makeAsyncIterator()
        let reply = try await Self.next(&answers)
        #expect(reply.state?.session?.name == "one" && reply.state?.notice == nil)
        rig.service.allowed = ["helium"]
        rig.service.stop()
        #expect(rig.service.connected == ["safari"])
        #expect(rig.service.seen.isEmpty)
        for (browser, isSafari) in [("safari", false), ("helium", true)] {
            let (app, helper) = LoopbackTransport.pair()
            try await helper.send(Frame(kind: .control, payload: IssueLinkRequest.hello(version: "27.0", browser: browser).data))
            await rig.service.serve(app, isSafari: isSafari)
        }
        helper.cancel()
        await serving.value
        await rig.finish()
    }

    // MARK: Links

    @Test func aSessionLinkLeadsToTheHostThatHasIt() async throws {
        let rig = try Rig(["a", "b"])
        try await rig.connect("a", [Self.session("one", host: "a", at: 1)])
        let onB = Self.session("two", host: "b", at: 2)
        #expect(rig.hosts.target(of: .session(onB.id), isSettled: false) == nil, "b hasn't answered yet")
        try await rig.connect("b", [onB])
        #expect(rig.hosts.target(of: .session(onB.id), isSettled: false) == .show(HostSession(host: rig.refs["b"]!, session: onB.id)))
        let unknown = SessionID(host: HostID(rawValue: "b"), local: "nope")
        #expect(rig.hosts.target(of: .session(unknown), isSettled: true) == .nothing)
        await rig.finish()
    }

    @Test func anIssueLinkShowsItsSessionElseStartsOneOnceTheHostsAnswered() async throws {
        let rig = try Rig(["a"])
        #expect(rig.hosts.target(of: .issue(Self.item), isSettled: false) == nil)
        #expect(rig.hosts.target(of: .issue(Self.item), isSettled: true) == .start(Self.item))
        let session = Self.session("one", host: "a", at: 1)
        try await rig.connect("a", [session])
        #expect(rig.hosts.target(of: .issue(Self.item), isSettled: true) == .show(HostSession(host: rig.refs["a"]!, session: session.id)))
        await rig.finish()
    }

    @Test func newSessionOpensOnTheWindowsHostUnlessOnlyAnotherHasTheRepository() async throws {
        let rig = try Rig(["a", "b"])
        let a = try #require(rig.refs["a"]), b = try #require(rig.refs["b"])
        #expect(rig.hosts.startHost(for: Self.item, window: a) == nil, "none connected")
        func projects(_ host: String, _ remote: String) -> [Project] { [GitRemoteRouteTests.project(host, "p", "P", remote: remote)] }
        try await rig.connect("a", [], projects: projects("a", "acme/other"))
        #expect(rig.hosts.startHost(for: Self.item, window: b) == a, "the window's host isn't connected")
        try await rig.connect("b", [], projects: projects("b", "git@github.com:acme/widgets.git"))
        #expect(rig.hosts.startHost(for: Self.item, window: a) == b)
        #expect(rig.hosts.startHost(for: Self.item, window: b) == b)
        let elsewhere = try #require(WorkItemRecognizer.item(for: "https://github.com/no/where/issues/1"))
        #expect(rig.hosts.startHost(for: elsewhere, window: a) == a, "the person picks the project there")
        await rig.finish()
    }

    @Test func aLinkWaitsForTheHostsAndLapses() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock, remoteWait: .seconds(10), remoteLifetime: .seconds(30))
        routes.requestLink(.issue(Self.item))
        await clock.waitForSleepers()
        clock.advance(by: .seconds(10))
        #expect(await waitFor { routes.linkWaitOver })
        #expect(routes.takeLink() == .issue(Self.item))
        #expect(routes.link == nil && !routes.linkWaitOver && routes.takeLink() == nil)
        routes.requestLink(.issue(Self.item))
        await clock.waitForSleepers()
        clock.advance(by: .seconds(10))
        #expect(await waitFor { routes.linkWaitOver })
        await clock.waitForSleepers()
        clock.advance(by: .seconds(20))
        #expect(await waitFor { routes.link == nil }, "it never pops up later")
    }
}
#endif
