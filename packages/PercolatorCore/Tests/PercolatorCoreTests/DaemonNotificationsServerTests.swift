import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `notifications.subscribe` over a server whose notifier is `HeldNotifications` (#177).
@Suite(.timeLimit(.minutes(1))) struct DaemonNotificationsServerTests {
    static let host = HostID(rawValue: "t")
    static let a = SessionID(host: host, local: "a")
    static let b = SessionID(host: host, local: "b")
    static let all = NotificationKind.allCases

    private static func start(_ notifications: HeldNotifications?) async throws -> (TempDir, DaemonServer) {
        let temp = try TempDir()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(), notifications: notifications,
            streamStopTimeout: .milliseconds(200)
        )
        try await server.start()
        return (temp, server)
    }

    private static func note(_ id: String, _ session: SessionID = a, _ kind: NotificationKind = .waiting) -> HostNotification {
        HostNotification(id: id, sessionID: session, kind: kind)
    }

    @Test func subscribeAnswersAcceptedThenPushesNotifications() async throws {
        let held = HeldNotifications()
        let (temp, server) = try await Self.start(held)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.waiting, .finished], viewing: [Self.b])))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await held.subscribes == [HeldNotifications.Call(kinds: [.waiting, .finished], viewing: [Self.b])])

        await held.push(Self.note("n1"))
        guard case .notification(let pushed)? = try await client.next() else { Issue.record("expected a notification"); return }
        #expect(pushed == Self.note("n1"))
    }

    @Test func aRepeatSubscribeUpdatesTheFiltersInPlace() async throws {
        let held = HeldNotifications()
        let (temp, server) = try await Self.start(held)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all)))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        try await client.send(2, .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.stopped], viewing: [Self.a])))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        // One subscription, updated in place (answered after the update): no restart, nothing given back.
        let first = try #require(await held.handedOut.first)
        #expect(await held.subscribes.count == 1)
        let updates = await held.updates
        #expect(updates.map(\.id) == [first])
        #expect(updates.map(\.call) == [HeldNotifications.Call(kinds: [.stopped], viewing: [Self.a])])
        #expect(await held.unsubscribed.isEmpty)
        #expect(await held.live == 1)

        // The new viewing and kinds take effect: a viewed session and a dropped kind are not pushed.
        await held.push(Self.note("viewed", Self.a, .stopped))
        await held.push(Self.note("wrong-kind", Self.b, .waiting))
        await held.push(Self.note("n1", Self.b, .stopped))
        guard case .notification(let pushed)? = try await client.next() else { Issue.record("expected a notification"); return }
        #expect(pushed.id == "n1")
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no duplicate push"); return }
    }

    @Test func aNotificationAroundARepeatSubscribeIsDeliveredOnce() async throws {
        let held = HeldNotifications()
        let (temp, server) = try await Self.start(held)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all)))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        await held.push(Self.note("before"))
        try await client.send(2, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all, viewing: [Self.b])))
        await held.push(Self.note("during"))
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        var ids: [String] = []
        var answered: Set<UInt64> = []
        while answered != [2, 3] {
            guard let envelope = try await client.next() else { Issue.record("connection ended"); return }
            switch envelope {
            case .notification(let notification): ids.append(notification.id)
            case .response(_, .failure(let error)): Issue.record("unexpected failure \(error)"); return
            case .response(let id, _): answered.insert(id)
            default: break
            }
        }
        await held.push(Self.note("after"))
        try await client.send(4, .projectAdd(ProjectAddParams(path: "/q")))
        // Pushes go out on the subscription's pump, answers on the request loop: nothing orders "after" before answer 4
        // (under load it came later and the read stopped short, #678). One pump sends in push order, so a duplicate of
        // an earlier one would still show before "after".
        var answeredFour = false
        while !answeredFour || !ids.contains("after") {
            guard let envelope = try await client.next() else { Issue.record("connection ended"); return }
            if case .notification(let notification) = envelope { ids.append(notification.id) }
            if case .response(4, _) = envelope { answeredFour = true }
        }
        #expect(ids == ["before", "during", "after"])
        #expect(await held.subscribes.count == 1)
    }

    @Test func subscribesSentBackToBackShareOneSubscription() async throws {
        let held = HeldNotifications()
        let (temp, server) = try await Self.start(held)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        // The second arrives while the first may still be subscribing: both answered, in order, one stream.
        try await client.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all)))
        try await client.send(2, .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.finished])))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted 1"); return }
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted 2"); return }
        #expect(await held.subscribes.count == 1)
        #expect(await held.updates.map(\.call) == [HeldNotifications.Call(kinds: [.finished], viewing: [])])
        #expect(await held.live == 1)

        await held.push(Self.note("waiting", Self.a, .waiting))
        await held.push(Self.note("n1", Self.a, .finished))
        guard case .notification(let pushed)? = try await client.next() else { Issue.record("expected a notification"); return }
        #expect(pushed.id == "n1")
    }

    @Test func repeatThenEmptyThenSubscribeAgainStartsAFreshStream() async throws {
        let held = HeldNotifications()
        let (temp, server) = try await Self.start(held)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all)))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        try await client.send(2, .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.waiting])))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        try await client.send(3, .notificationsSubscribe(NotificationsSubscribeParams(kinds: [])))
        guard case .response(3, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await held.live == 0)
        #expect(await held.allReleased)

        try await client.send(4, .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.stopped])))
        guard case .response(4, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await held.subscribes.count == 2)
        #expect(await held.live == 1)
        await held.push(Self.note("n1", Self.a, .stopped))
        guard case .notification(let pushed)? = try await client.next() else { Issue.record("expected a notification"); return }
        #expect(pushed.id == "n1")
        try await client.send(5, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(5, .project(_))? = try await client.next() else { Issue.record("expected no duplicate push"); return }

        client.connection.cancel()
        #expect(await pollUntil { await held.allReleased })
        #expect(await held.live == 0)
    }

    @Test func aRepeatSubscribeRacingTheConnectionDropReleasesTheSubscription() async throws {
        let held = HeldNotifications()
        let (temp, server) = try await Self.start(held)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        try await client.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all)))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        try await client.send(2, .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.waiting])))
        client.connection.cancel()
        #expect(await pollUntil { await held.allReleased })
        #expect(await held.live == 0)

        // The server still serves the next connection.
        var next = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { next.connection.cancel() }
        try await next.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all)))
        guard case .response(1, .accepted)? = try await next.next() else { Issue.record("expected accepted"); return }
        #expect(await held.live == 1)
    }

    @Test func emptyKindsUnsubscribes() async throws {
        let held = HeldNotifications()
        let (temp, server) = try await Self.start(held)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all)))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        try await client.send(2, .notificationsSubscribe(NotificationsSubscribeParams(kinds: [])))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        // Answered once the stream is done: released, and no new subscription made.
        #expect(await held.allReleased)
        #expect(await held.subscribes.count == 1)
        await held.push(Self.note("n1"))
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no push after unsubscribe"); return }
    }

    @Test func viewingIsPerConnection() async throws {
        let held = HeldNotifications()
        let (temp, server) = try await Self.start(held)
        defer { temp.remove() }
        defer { await server.stop() }
        var showingA = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { showingA.connection.cancel() }
        var showingB = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { showingB.connection.cancel() }

        try await showingA.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all, viewing: [Self.a])))
        guard case .response(1, .accepted)? = try await showingA.next() else { Issue.record("expected accepted"); return }
        try await showingB.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all, viewing: [Self.b])))
        guard case .response(1, .accepted)? = try await showingB.next() else { Issue.record("expected accepted"); return }

        await held.push(Self.note("na", Self.a))
        await held.push(Self.note("nb", Self.b))
        guard case .notification(let toA)? = try await showingA.next() else { Issue.record("expected a notification"); return }
        guard case .notification(let toB)? = try await showingB.next() else { Issue.record("expected a notification"); return }
        #expect(toA.id == "nb")
        #expect(toB.id == "na")
    }

    @Test func withoutANotifierSubscribeIsRefused() async throws {
        let (temp, server) = try await Self.start(nil)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }
        try await client.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all)))
        guard case .response(1, .failure(let error))? = try await client.next() else { Issue.record("expected a failure"); return }
        #expect(error.code == .invalidRequest)
    }

    @Test func closingTheConnectionReleasesTheSubscription() async throws {
        let held = HeldNotifications()
        let (temp, server) = try await Self.start(held)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        try await client.send(1, .notificationsSubscribe(NotificationsSubscribeParams(kinds: Self.all)))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        client.connection.cancel()
        #expect(await pollUntil { await held.allReleased })
        #expect(await held.live == 0)
    }

    /// `Daemon` wires its `HostNotifier` into the server: a session's turn ending (unread on) reaches a subscribed client.
    @Test func theDaemonPushesASessionsTransition() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        defer { await daemon.stop() }
        var client = try await EnvelopeClient.connect(to: paths.socket)
        defer { client.connection.cancel() }

        try await client.send(1, .projectAdd(ProjectAddParams(path: repo.path)))
        var project: Project?
        while project == nil, let envelope = try await client.next() {
            if case .response(_, .failure(let error)) = envelope { Issue.record("unexpected failure \(error)"); return }
            if case .response(1, .project(let added)) = envelope { project = added }
        }
        let added = try #require(project)
        let home = try await daemon.manager.createSession(SessionCreateParams(projectID: added.id, name: "home", workspace: .root)).session.id
        try await client.send(2, .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.finished])))
        var accepted = false
        while !accepted, let envelope = try await client.next() {
            if case .response(_, .failure(let error)) = envelope { Issue.record("unexpected failure \(error)"); return }
            if case .response(2, .accepted) = envelope { accepted = true }
        }
        _ = try await daemon.manager.store.updateSession(home) { $0.agents[0].unread = true }
        var pushed: HostNotification?
        while pushed == nil, let envelope = try await client.next() {
            if case .response(_, .failure(let error)) = envelope { Issue.record("unexpected failure \(error)"); return }
            if case .notification(let notification) = envelope { pushed = notification }
        }
        #expect(pushed?.sessionID == home)
        #expect(pushed?.kind == .finished)
    }

    /// `Daemon` wires its terminals' OSC alerts into the notifier (#194): a program in a terminal nobody is attached to
    /// prints OSC 777, and a subscribed client gets one `terminal` notification with the sanitized text.
    @Test func theDaemonPushesATerminalsOSCNotification() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let shell = try FakeShell(directory: temp.url)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, terminalShell: shell.executable)
        try await daemon.start()
        defer { await daemon.stop() }
        var client = try await EnvelopeClient.connect(to: paths.socket)
        defer { client.connection.cancel() }

        try await client.send(1, .projectAdd(ProjectAddParams(path: repo.path)))
        var project: Project?
        while project == nil, let envelope = try await client.next() {
            if case .response(_, .failure(let error)) = envelope { Issue.record("unexpected failure \(error)"); return }
            if case .response(1, .project(let added)) = envelope { project = added }
        }
        let added = try #require(project)
        let home = try await daemon.manager.createSession(SessionCreateParams(projectID: added.id, name: "home", workspace: .root)).session.id
        try await client.send(2, .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.terminal])))
        var accepted = false
        while !accepted, let envelope = try await client.next() {
            if case .response(_, .failure(let error)) = envelope { Issue.record("unexpected failure \(error)"); return }
            if case .response(2, .accepted) = envelope { accepted = true }
        }
        let terminal = try await daemon.manager.openTerminal(TerminalOpenParams(sessionID: home, preset: nil, cols: 80, rows: 24))
        let line = #"printf \033]777;notify;Tests\342\200\217;12  passed\001\033\\"# + "\n"
        #expect(await daemon.terminals.write(Data(line.utf8), to: terminal.id))
        var pushed: HostNotification?
        while pushed == nil, let envelope = try await client.next() {
            if case .response(_, .failure(let error)) = envelope { Issue.record("unexpected failure \(error)"); return }
            if case .notification(let notification) = envelope { pushed = notification }
        }
        #expect(pushed?.sessionID == home)
        #expect(pushed?.kind == .terminal)
        #expect(pushed?.terminalID == terminal.id)
        #expect(pushed?.title == "Tests")
        #expect(pushed?.body == "12 passed")
    }
}
