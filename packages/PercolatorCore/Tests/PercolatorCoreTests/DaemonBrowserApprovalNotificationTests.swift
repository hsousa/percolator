import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// `Daemon.installBrowserApprovals` wires `BrowserApprovals.notify` to the notifier (#321): a regression to a no-op fails here.
@Suite(.serialized, .timeLimit(.minutes(2))) struct DaemonBrowserApprovalNotificationTests {
    @Test(.timeLimit(.minutes(1)))
    func aPendingApprovalNotifiesSubscribersThatAreNotViewingTheSession() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(), browserApp: { nil })
        try await daemon.start()
        defer { await daemon.stop() }

        let (admin, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await admin.close() } }
        guard case let .project(project) = try await admin.request(.projectAdd(ProjectAddParams(path: repo.path))),
              case let .sessionCreated(created) = try await admin.request(
                .sessionCreate(SessionCreateParams(projectID: project.id, name: "Fix Sync", workspace: .newWorktree(branch: nil, baseRef: nil)))) else {
            Issue.record("expected a project and a session"); return
        }
        let session = created.session.id

        let (listener, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await listener.close() } }
        let (viewer, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        let heard = try await listener.follow(notifications: NotificationsSubscribeParams(kinds: [.browserApproval], viewing: []))
        let seen = try await viewer.follow(notifications: NotificationsSubscribeParams(kinds: [.browserApproval], viewing: [session]))

        // Wired to the global config on every check (#962): the default lets a public site through, `ask` prompts.
        try await Self.askForSite(daemon, session)
        #expect(await daemon.browser.pendingApprovals().isEmpty)
        try Data(#"{"browser":{"publicSites":"ask"}}"#.utf8).write(to: paths.configFile)

        async let gate: Void = Self.askForSite(daemon, session)
        var iterator = heard.makeAsyncIterator()
        let notification = await iterator.next()
        #expect(notification?.kind == .browserApproval)
        #expect(notification?.sessionID == session)
        #expect(notification?.title == "example.com")

        // Resolve the prompt so the gate call returns, then close the viewer: its stream ends with whatever it was sent.
        let pending = await daemon.browser.pendingApprovals()
        #expect(pending.count == 1)
        if let id = pending.first?.id { try await daemon.browser.answerApproval(BrowserSitesAnswerParams(requestID: id, answer: .deny)) }
        _ = try? await gate
        await viewer.close()
        var delivered: [HostNotification] = []
        for await item in seen { delivered.append(item) }
        #expect(delivered.isEmpty)
    }

    /// #547: `enforcePersonGate` hands the browser the person gate's origin words, so an unverified caller's site prompt
    /// names where it runs (here: this test process, outside every session).
    @Test(.timeLimit(.minutes(1)))
    func anUnverifiedCallersPromptNamesWhereItRuns() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(), browserApp: { nil })
        try await daemon.start()
        defer { await daemon.stop() }
        let (admin, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await admin.close() } }
        guard case let .project(project) = try await admin.request(.projectAdd(ProjectAddParams(path: repo.path))),
              case let .sessionCreated(created) = try await admin.request(
                .sessionCreate(SessionCreateParams(projectID: project.id, name: "Fix Sync", workspace: .newWorktree(branch: nil, baseRef: nil)))) else {
            Issue.record("expected a project and a session"); return
        }
        await daemon.enforcePersonGate()

        let (stranger, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .cli)
        async let opened = stranger.request(.browserOpen(BrowserOpenParams(sessionID: created.session.id, url: "https://example.com/")))
        #expect(await waitFor { await daemon.browser.pendingApprovals().count == 1 })
        let prompt = try #require(await daemon.browser.pendingApprovals().first)
        let me = try #require(PeerProcess.program(of: getpid()))
        #expect(prompt.asker == PersonOrigin.text(.program(me), session: nil))
        try await daemon.browser.answerApproval(BrowserSitesAnswerParams(requestID: prompt.id, answer: .deny))
        guard case .failure(let error) = try await opened else { Issue.record("expected a refusal"); return }
        #expect(error.code == .siteDenied)
        await stranger.close()
    }

    private static func askForSite(_ daemon: Daemon, _ session: SessionID) async throws {
        try await daemon.browser.authorizeAgentOpen(session: session, url: "https://example.com/")
    }
}
