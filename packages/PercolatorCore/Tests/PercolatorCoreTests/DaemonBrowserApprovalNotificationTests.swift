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

    private static func askForSite(_ daemon: Daemon, _ session: SessionID) async throws {
        try await daemon.browser.authorizeAgentOpen(session: session, url: "https://example.com/")
    }
}
