import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// #1240 (ADR 0039): agents use every site without asking, whatever an older config or client says.
@Suite(.serialized, .timeLimit(.minutes(2))) struct DaemonBrowserSitesTests {
    /// A real daemon with `browser.publicSites: ask` left in its config: an agent-origin caller (an unverified local
    /// client, #520) opens localhost, LAN, tailnet and public pages at once; nobody is notified or asked.
    @Test(.timeLimit(.minutes(1)))
    func agentOriginOpensOfEverySiteNeverAsk() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        try Data(#"{"browser":{"publicSites":"ask"}}"#.utf8).write(to: paths.configFile)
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
        let heard = try await listener.follow(notifications: NotificationsSubscribeParams(kinds: [.browserApproval], viewing: []))
        await daemon.enforcePersonGate()

        let (stranger, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .cli)
        for url in ["http://localhost:4778/docs", "http://127.0.0.1:4778/", "http://192.168.1.5/", "http://box.tail1234.ts.net/", "https://example.com/"] {
            guard case .browserTab(let tab) = try await stranger.request(.browserOpen(BrowserOpenParams(sessionID: session, url: url))) else {
                Issue.record("\(url) wasn't opened"); continue
            }
            #expect(await daemon.manager.store.session(session)?.browserTabs?.first { $0.id == tab }?.url == url)
        }
        await stranger.close()
        await listener.close()
        var notified: [HostNotification] = []
        for await item in heard { notified.append(item) }
        #expect(notified.isEmpty)
    }

    /// 26.1 clients' Settings > Browser sites and approval sheet: answered as if nothing were saved or pending, and their
    /// `browser.publicSites` setting is accepted without touching the config file.
    @Test(.timeLimit(.minutes(1)))
    func olderClientsSiteRequestsAreHarmlessNoOps() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(), browserApp: { nil })
        try await daemon.start()
        defer { await daemon.stop() }
        let (admin, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await admin.close() } }

        #expect(try await admin.request(.browserSitesList(BrowserSitesProject(project: "/p")))
            == .browserSiteGrants(BrowserSiteGrantList(grants: [], persisted: true)))
        #expect(try await admin.request(.browserSitesRevoke(BrowserSitesRevokeParams(project: "/p", site: "a.test"))) == .accepted)
        guard case .failure(let answer) = try await admin.request(
            .browserSitesAnswer(BrowserSitesAnswerParams(requestID: "r1", answer: .allow))) else {
            Issue.record("an answer with nothing pending"); return
        }
        #expect(answer.code == .notFound)

        let before = try? Data(contentsOf: paths.configFile)
        for value in [HostSettingValue.string("ask"), .unset] {
            #expect(try await admin.request(.hostSetSetting(HostSettingParams(key: HostSettingKey.browserPublicSites, value: value))) == .accepted)
        }
        #expect((try? Data(contentsOf: paths.configFile)) == before, "nothing written")
        #expect(await daemon.manager.store.hostSettings?.browserPublicSites == nil, "never published")
    }
}
