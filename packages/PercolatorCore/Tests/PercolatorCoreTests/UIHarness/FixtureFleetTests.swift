import Darwin
import Foundation
@testable import PercolatorClient
@testable import PercolatorCore
import PercolatorProtocol
@testable import PercolatorUIHarnessKit
import Testing
import PercolatorMCPKit

/// The harness against the real `percolatord` built next to the test bundle: what a fixture holds, that the iOS app's
/// pairing path (`HostsStore.addHost(link:)`) reaches it, that fixtures run side by side, and that nothing outlives a
/// stop or a failed start.
@Suite(.timeLimit(.minutes(2))) struct FixtureFleetTests {
    static func daemon() throws -> URL {
        try #require(BundledExecutable.locate("percolatord"), "percolatord isn't built next to the test bundle")
    }

    static func fleet(root: URL) throws -> FixtureFleet {
        FixtureFleet(binary: try daemon(), homeRoot: root, startupTimeout: TestTiming.beyondTheTimeLimit)
    }

    static func homes(in root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix("pci-") }
    }

    @Test func aFixtureHoldsTheSpecAndPairsTheWayTheIOSAppDoes() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", sessions: ["main", "feature"]))
        #expect(info.project == "app")
        #expect(info.sessions.map(\.name) == ["app", "feature"])
        #expect(info.sessions.allSatisfy { $0.id.hasPrefix("\(info.hostID):") })
        // The daemon picked its port (`PERCOLATOR_REMOTE_ANY_PORT`); the fixture reports the one it bound, which the link names too.
        #expect(info.remotePort != 0)
        let link = try PairingLink.parse(info.link)
        #expect(link.urls == ["ws://127.0.0.1:\(info.remotePort)"])

        let paired = try await Self.pairAsTheApp(link: link, in: temp.url)
        #expect(paired == .connected(sessions: 2))
        #expect(await fleet.stop(info.id))
    }

    /// `archived` (#892): those sessions are made, then archived; the fixture still lists them (their ids name them).
    @Test func archivedSessionsAreArchivedInTheDaemon() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", sessions: ["main", "feature", "fix"], archived: ["fix"]))
        #expect(info.sessions.map(\.name) == ["app", "feature", "fix"])
        let link = try PairingLink.parse(info.link)
        let paired = try await Self.pairAsTheApp(link: link, in: temp.url)
        // The archived one is not live: two sessions listed.
        #expect(paired == .connected(sessions: 2))
        #expect(await fleet.stop(info.id))
    }

    /// A spec's group (#621): its projects (homes only) added and grouped first, the spec's project left top-level after it.
    @Test @MainActor func aGroupSpecAddsItsProjectsInOneGroupBeforeTheProject() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "loose", group: .init(name: "Work", projects: ["alpha", "beta"])))
        #expect(info.sessions.map(\.name) == ["loose"])

        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: temp.url.appending(path: "hosts-group.json"), secrets: secrets)
        let hosts = HostsStore(registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "UI test", clientKind: .test)
        let connection = try hosts.addHost(link: try PairingLink.parse(info.link))
        await waitUntil { connection.store.projects.count == 3 && !connection.store.sidebar.entries.isEmpty }
        let store = connection.store
        let model = SidebarModel(projects: store.projects, sessions: store.sidebarSessions, layout: store.sidebar)
        let shown = model.items.map { item in
            switch item {
            case .group(let header): "[\(header.name)]"
            case .project(let section): section.name
            }
        }
        #expect(shown == ["[Work]", "alpha", "beta", "loose"])
        await hosts.stopAll()
        #expect(await fleet.stop(info.id))
    }

    /// #1141: `personGate` restarts the fixture with the person-only gate on, on the port the phone paired with (it
    /// reconnects by itself); `personAsk` then asks the paired phone (a person) and returns its Deny. Unknown ids: false/nil.
    @Test @MainActor func aGatedFixtureAsksThePairedPhoneAndReturnsItsAnswer() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app"))
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: temp.url.appending(path: "hosts-person.json"), secrets: secrets)
        let hosts = HostsStore(registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "UI test", clientKind: .ios)
        let connection = try hosts.addHost(link: try PairingLink.parse(info.link))
        await waitUntil { if case .connected = connection.store.connection { true } else { false } }
        let daemon = try #require(await fleet.daemon(info.id))
        let before = try #require(await daemon.processIdentifier)

        #expect(try await fleet.personGate(info.id))
        #expect(await daemon.processIdentifier != before, "a new daemon process")
        #expect(try await fleet.personGate("nope") == false)
        let outcome = Task { try await fleet.personAsk(info.id) }
        // Pending only once the phone is linked again (the daemon replays pending requests after the Welcome).
        await waitUntil { !connection.store.pendingPersonApprovals.isEmpty }
        let request = try #require(connection.store.pendingPersonApprovals.first)
        #expect(request.summary.isEmpty == false)
        try await connection.store.answerPersonApproval(request.id, allow: false)
        #expect(try await outcome.value == FixturePersonOutcome(outcome: .refused, code: "personDenied"))
        #expect(try await fleet.personAsk("nope") == nil)

        await hosts.stopAll()
        #expect(await fleet.stop(info.id))
    }

    /// #1173: a repo file as on disk now; a missing one throws; an unknown fixture has none. Unstarted daemon: only the
    /// home is read.
    @Test func aRepoFileIsReadFromTheFixturesHome() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let daemon = try FixtureDaemon(binary: try Self.daemon(), homeRoot: temp.url)
        let repo = await daemon.home.appending(path: "repos/demo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try Data("# demo\ntyped on the phone".utf8).write(to: repo.appending(path: "README.md"))
        #expect(try await daemon.readFile(FixtureFileRead(project: "demo", path: "README.md")).text == "# demo\ntyped on the phone")
        await #expect(throws: (any Error).self) { try await daemon.readFile(FixtureFileRead(project: "demo", path: "gone.md")) }
        try Data([0xFF, 0xFE, 0x00]).write(to: repo.appending(path: "binary"))
        await #expect(throws: FixtureError.self) { try await daemon.readFile(FixtureFileRead(project: "demo", path: "binary")) }
        let fleet = try Self.fleet(root: temp.url)
        #expect(try await fleet.readFile("nope", FixtureFileRead(project: "demo", path: "README.md")) == nil)
    }

    /// #1173: the fixture's daemon opens a file's preview tab (as a local client) and the fleet reads the repo file.
    @Test func aPreviewOpensInTheFixtureAndItsFileReadsThroughTheFleet() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app"))
        let session = try #require(info.sessions.first).id
        #expect(try await fleet.openPreview(info.id, FixturePreviewOpen(session: session, path: "README.md")))
        #expect(try await fleet.readFile(info.id, FixtureFileRead(project: "app", path: "README.md"))?.text == "# app\n")
        #expect(try await fleet.openPreview("nope", FixturePreviewOpen(session: session, path: "README.md")) == false)
        await #expect(throws: FixtureError.self) { try await fleet.openPreview(info.id, FixturePreviewOpen(session: "bad", path: "README.md")) }
        #expect(await fleet.stop(info.id))
    }

    /// #1647: the fixture's daemon opens a browser tab at a URL, with no browser host needed.
    @Test func aBrowserTabOpensInTheFixtureThroughTheFleet() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app"))
        let session = try #require(info.sessions.first).id
        let open = FixtureBrowserOpen(session: session, url: "https://a.test/")
        #expect(try await fleet.openBrowser(info.id, open))
        let layout = try #require(try await fleet.layout(info.id, FixtureLayoutRead(session: session)))
        #expect((layout.main + layout.side + layout.bottom).contains { if case .browser = $0 { true } else { false } })
        // #1681: held from the start, as after Take Over.
        #expect(try await fleet.openBrowser(info.id, FixtureBrowserOpen(session: session, url: "https://b.test/", held: true)))
        #expect(try await fleet.openBrowser("nope", open) == false)
        await #expect(throws: FixtureError.self) { try await fleet.openBrowser(info.id, FixtureBrowserOpen(session: "bad", url: "https://a.test/")) }
        #expect(await fleet.stop(info.id))
    }

    /// #1263: a session's daemon layout as a local client reads it; an unknown session throws, an unknown fixture has none.
    @Test func aSessionsLayoutReadsThroughTheFleet() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app"))
        let session = try #require(info.sessions.first).id
        let layout = try #require(try await fleet.layout(info.id, FixtureLayoutRead(session: session)))
        #expect(!layout.main.isEmpty)
        #expect(try await fleet.layout("nope", FixtureLayoutRead(session: session)) == nil)
        await #expect(throws: FixtureError.self) { try await fleet.layout(info.id, FixtureLayoutRead(session: "bad")) }
        await #expect(throws: FixtureError.self) {
            try await fleet.layout(info.id, FixtureLayoutRead(session: "\(info.hostID):missing"))
        }
        #expect(await fleet.stop(info.id))
    }

    /// #1248: the fixture's daemon accepts a holding restart when idle (an idle one stops at once: no launchd here).
    @Test func aRestartWhenIdleReachesTheFixturesDaemon() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app"))
        #expect(try await fleet.restartWhenIdle(info.id))
        #expect(try await fleet.restartWhenIdle("nope") == false)
        _ = await fleet.stop(info.id)
    }

    /// #1141: a stop (test teardown) that lands while a gated restart is under way wins: nothing starts in the removed
    /// home, the restart throws.
    @Test func aStoppedFixtureNeverRestarts() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let daemon = try FixtureDaemon(binary: try Self.daemon(), homeRoot: temp.url)
        try await daemon.start(timeout: TestTiming.beyondTheTimeLimit)
        await daemon.stop()
        await #expect(throws: FixtureError.self) { try await daemon.restartWithPersonGate(timeout: TestTiming.beyondTheTimeLimit) }
        #expect(!(await daemon.isRunning))
        #expect(Self.homes(in: temp.url).isEmpty)
    }

    /// Without a running agent there is no MCP config to take a token from: the lookup fails once the wait is over
    /// (zero: one look); only the session's own agent's config counts. Unstarted daemons: only the home is read.
    @Test func anAgentsMcpEnvironmentIsItsOwnSessionsConfig() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let daemon = try FixtureDaemon(binary: try Self.daemon(), homeRoot: temp.url)
        let session = try #require(SessionID(string: "ui-x:s1"))
        await #expect(throws: FixtureError.self) { try await daemon.mcpEnvironment(for: session, timeout: .zero) }

        let directory = await daemon.home.appending(path: "tmp/mcp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appending(path: "a-bad.json"))
        #expect(FixtureDaemon.mcpEnvironment(in: directory, session: session) == nil, "an unreadable config is skipped")
        try Data(#"{"mcpServers":{"percolator":{"env":{"PERCOLATOR_MCP_SESSION":"ui-x:other","PERCOLATOR_MCP_TOKEN":"t"}}}}"#.utf8)
            .write(to: directory.appending(path: "b-other.json"))
        #expect(FixtureDaemon.mcpEnvironment(in: directory, session: session) == nil, "another session's agent")
        let own = ["PERCOLATOR_MCP_SESSION": "ui-x:s1", "PERCOLATOR_MCP_SOCKET": "/nope"]
        try JSONSerialization.data(withJSONObject: ["mcpServers": ["percolator": ["env": own]]])
            .write(to: directory.appending(path: "c-agent.json"))
        #expect(FixtureDaemon.mcpEnvironment(in: directory, session: session) == own)
        #expect(try await daemon.mcpEnvironment(for: session, timeout: .zero) == own)
        await daemon.stop()
    }

    /// `fakeClaudeTurn` (#982): the root session's agent answered the fixture's prompt with the recorded turn.
    @Test func aFakeTurnSpecSeedsASessionWhoseAgentHasRunATurn() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", fakeClaudeTurn: .text))
        let (snapshot, client, _) = try await Self.rootSnapshot(info, in: fleet)
        let text = String(describing: snapshot.conversation.items)
        #expect(text.contains(FixtureSpec.FakeTurn.text.prompt))
        #expect(text.contains("Hello from Claude."))
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `prompt` (#438): a later session that ran no turn starts the fake on the prompt and waits on its approval; an
    /// unknown fixture is `false`, a session it lacks an error.
    @Test func aPromptStartsTheApprovalTurnInASessionThatRanNone() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", sessions: ["main", "asks"], fakeClaudeTurn: .text))
        let (_, client, events) = try await Self.snapshot(info, session: 1, in: fleet)
        let prompt = FixturePrompt(session: info.sessions[1].id, text: FixtureSpec.FakeTurn.approval.prompt)
        #expect(try await fleet.prompt(info.id, prompt))
        var asked = false
        for await event in events {
            if case .permissionRequested(let request) = event.event {
                asked = request.toolName == "Bash"
                break
            }
        }
        #expect(asked)
        #expect(try await fleet.prompt("nope", prompt) == false)
        await #expect(throws: FixtureError.self) {
            try await fleet.prompt(info.id, FixturePrompt(session: "\(info.hostID):nope", text: "x"))
        }
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// A project's workspace (#1636) has no agent until something is asked in it: `prompt` adds one.
    @Test func aPromptInTheProjectsWorkspaceAddsItsAgent() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", fakeClaudeTurn: .text))
        let workspace = try #require(info.workspaceID)
        #expect(!info.sessions.map(\.id).contains(workspace))
        #expect(try await fleet.layout(info.id, FixtureLayoutRead(session: workspace))?.main.isEmpty == true)
        #expect(try await fleet.prompt(info.id, FixturePrompt(session: workspace, text: FixtureSpec.FakeTurn.approval.prompt)))
        let main = try #require(try await fleet.layout(info.id, FixtureLayoutRead(session: workspace))).main
        #expect(main.count == 1 && main.allSatisfy { if case .agent = $0 { true } else { false } })
        #expect(await fleet.stop(info.id))
    }

    /// `.toolRun` (#847): five calls in a row (one failed; four group, the closing Edit keeps its row), then the closing text.
    @Test func theToolRunTurnRunsItsCallsInARow() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", fakeClaudeTurn: .toolRun))
        let (snapshot, client, _) = try await Self.rootSnapshot(info, in: fleet)
        let text = String(describing: snapshot.conversation.items)
        for call in 1...5 { #expect(text.contains("toolu_g\(call)")) }
        #expect(text.contains("Ran the checks"))
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `.fileLinks` (#479): the repo holds the files (committed), the turn runs its `Read` of `shot.png`, then the reply
    /// names the files. The picture the result carries is the iOS lane's (`TranscriptFileLinksUITests`).
    @Test func theFileLinksTurnReadsThePictureFromTheRepoAndNamesTheFiles() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", fakeClaudeTurn: .fileLinks))
        for (path, data) in FixtureSpec.FakeTurn.fileLinksFiles where path.hasSuffix(".md") {
            #expect(try await fleet.readFile(info.id, FixtureFileRead(project: "app", path: path))?.text == String(decoding: data, as: UTF8.self))
        }
        let (snapshot, client, _) = try await Self.rootSnapshot(info, in: fleet)
        let text = String(describing: snapshot.conversation.items)
        #expect(text.contains("toolu_read"))
        #expect(text.contains("THE-END-MARKER"))
        #expect(text.contains("docs/spec.md"))
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `.todos` (#926): the seeded turn writes two open tasks; the next prompt finishes both, the one after only answers.
    @Test func theTodosTurnOpensAListTheNextPromptsFinishAndPass() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", fakeClaudeTurn: .todos))
        let (snapshot, client, events) = try await Self.rootSnapshot(info, in: fleet)
        let seeded = String(describing: snapshot.conversation.items)
        #expect(seeded.contains("toolu_t1") && seeded.contains("Planned the work in two steps."))
        #expect(!seeded.contains("toolu_t2"))
        var completions = events.compactMap { event -> Bool? in
            if case .turnCompleted = event.event { return true }
            return nil
        }.makeAsyncIterator()
        for prompt in ["finish", "thanks"] {
            try await client.prompt(prompt, to: snapshot.agentID)
            #expect(await completions.next() == true, "\(prompt) never finished")
        }
        await client.close()
        let (after, again, _) = try await Self.rootSnapshot(info, in: fleet)
        let text = String(describing: after.conversation.items)
        #expect(text.contains("toolu_t2") && text.contains("Finished both steps.") && text.contains("Nothing left to do."))
        await again.close()
        #expect(await fleet.stop(info.id))
    }

    /// `.backgroundTask` (#926): one background command left running after the turn.
    @Test func theBackgroundTaskTurnLeavesACommandRunning() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", fakeClaudeTurn: .backgroundTask))
        let (snapshot, client, _) = try await Self.rootSnapshot(info, in: fleet)
        #expect(String(describing: snapshot.conversation.items).contains("Started the build in the background."))
        let task = try #require(snapshot.conversation.tasks.first)
        #expect(snapshot.conversation.tasks.count == 1)
        #expect(task.isRunning)
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// #1084: the fake records its conversation where Claude would (under the agent's own conversation id), so the daemon
    /// forks the text turn's reply as it forks a real one (the iOS Fork page's UI test).
    @Test func theTextTurnsReplyForks() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", fakeClaudeTurn: .text))
        let (snapshot, client, _) = try await Self.rootSnapshot(info, in: fleet)
        let session = try #require(SessionID(string: info.sessions[0].id))
        let params = SessionForkParams(
            sessionID: session, agentID: snapshot.agentID, messageID: "msg_011Cg6Xj7vkYfD92SJht6H9j", workspace: .same, name: "app fork")
        // The fake writes its transcript file just after the reply the daemon already shows: on a loaded machine the
        // fork point can lag it (#1234), so `forkPointNotFound` is retried; anything else is the answer.
        var answer: Response?
        _ = try await waitFor(every: .milliseconds(100)) {
            answer = try await client.request(.sessionFork(params))
            if case .failure(let error) = answer, error.code == .forkPointNotFound { return false }
            return true
        }
        guard case .sessionCreated(let created) = answer else {
            Issue.record("the fork wasn't created: \(String(describing: answer))")
            return
        }
        #expect(created.session.name == "app fork")
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `folders` (#1084): made beside the project's repo, never added.
    @Test func foldersAreMadeButNotAdded() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", folders: ["other", "shop/api"]))
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        #expect(welcome.snapshot.projects.map(\.name) == ["app"])
        let repos = await daemon.home.appending(path: "repos")
        #expect(FileManager.default.fileExists(atPath: repos.appending(path: "other/.git").path))
        #expect(FileManager.default.fileExists(atPath: repos.appending(path: "shop/api/.git").path))
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `usedFolders` (#1728): suggested by the fixture's daemon, most recent first, and nothing of this Mac's own stores.
    @Test func usedFoldersAreSuggested() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", folders: ["one", "two", "three"], usedFolders: ["two", "one"]))
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, _) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        guard case .hostUsedRepositories(let used) = try await client.request(.hostUsedRepositories(HostUsedRepositoriesParams())) else {
            Issue.record("no suggestions")
            return
        }
        #expect(used.repositories.map(\.name) == ["two", "one"])
        #expect(used.repositories.map(\.conversations) == [2, 2])
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `changedFiles` (#441): left changed in the project's checkout, uncommitted: README.md (committed) modified, the
    /// others new, each long enough to fill a card.
    @Test func changedFilesAreLeftUncommittedInTheCheckout() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", changedFiles: ["README.md", "Sources/App/main.swift"]))
        let daemon = try #require(await fleet.daemon(info.id))
        let repo = await daemon.home.appending(path: "repos/app")
        let readme = try String(contentsOf: repo.appending(path: "README.md"), encoding: .utf8)
        #expect(readme.hasPrefix("# app\n") && readme.count > "# app\n".count)
        let added = try String(contentsOf: repo.appending(path: "Sources/App/main.swift"), encoding: .utf8)
        #expect(added.split(separator: "\n").count >= FixtureSpec.changedFileLines)
        // Nothing committed: HEAD still holds only README.md as made.
        let (client, _) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        let (summary, _) = try await client.follow(diff: try #require(SessionID(string: info.sessions[0].id)), scope: .session)
        #expect(Set(summary.files.map(\.path)) == ["README.md", "Sources/App/main.swift"])
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `failedSetup` (#1731): the project says so, and the terminals opened afterwards work.
    @Test func aFailedSetupIsReported() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", sessions: ["main", "fix"], failedSetup: "npm ci"))
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        let failure = try #require(welcome.snapshot.projects.first?.setup?.failure)
        #expect(failure.command == "npm ci" && failure.exitCode == FixtureSpec.failedSetupExitCode && failure.session == "fix")
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `committedConfig` (#1541): what the project's own config asks to run waits for approval in its root session.
    @Test func aCommittedConfigWaitsForApproval() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(
            project: "app", committedConfig: #"{"terminals":[{"name":"build","command":"make"}]}"#))
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        let project = try #require(welcome.snapshot.projects.first)
        guard case let .projectTrust(status) = try await client.request(.projectTrust(ProjectTrustTarget(projectID: project.id))) else {
            Issue.record("expected the trust status")
            return
        }
        #expect(status.state == .untrusted && status.items.count == 1)
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `terminalProgram` (#1394): a terminal reports it as the program in its foreground.
    @Test func aTerminalRunsAsTheSpecsProgram() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", terminalProgram: "nvim"))
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, _) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        let session = try #require(SessionID(string: info.sessions[0].id))
        let terminal = try await client.openTerminal(session: session, cols: 80, rows: 24)
        #expect(try await waitFor(every: .milliseconds(200)) {
            let (other, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
            await other.close()
            return welcome.snapshot.sessions.flatMap(\.terminals).first { $0.id == terminal.id }?.program?.first == "nvim"
        })
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `turnInEverySession` (#796): every live session's agent has run the turn, not only the root's (a session switch
    /// between two transcripts), its prompt naming the session (which transcript shows tells them apart); without it the
    /// later sessions start empty.
    @Test func aTurnInEverySessionSeedsEachLiveSession() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let spec = FixtureSpec(
            project: "app", sessions: ["app", "other", "gone"], archived: ["gone"], fakeClaudeTurn: .text,
            turnInEverySession: true)
        let info = try await fleet.start(spec)
        let names = ["app", "other"]
        for (index, name) in names.enumerated() {
            let (snapshot, client, _) = try await Self.snapshot(info, session: index, in: fleet)
            let text = String(describing: snapshot.conversation.items)
            #expect(text.contains("Hello from Claude."), "session \(name)")
            #expect(text.contains(spec.prompt(inSession: name) ?? "-"), "session \(name)")
            #expect(!text.contains(spec.prompt(inSession: names[1 - index]) ?? "-"), "session \(name)")
            await client.close()
        }
        #expect(spec.prompt(inSession: "other") == "Say hello to the phone in other")
        #expect(FixtureSpec(fakeClaudeTurn: .text).prompt(inSession: "other") == "Say hello to the phone")
        #expect(FixtureSpec().prompt(inSession: "other") == nil)
        #expect(await fleet.stop(info.id))

        let plain = try await fleet.start(FixtureSpec(project: "app", sessions: ["app", "other"], fakeClaudeTurn: .text))
        let (snapshot, client, _) = try await Self.snapshot(plain, session: 1, in: fleet)
        #expect(snapshot.conversation.items.isEmpty)
        await client.close()
        #expect(await fleet.stop(plain.id))
    }

    /// An older harness client's spec (no `turnInEverySession`) decodes with it off.
    @Test func aSpecWithoutTurnInEverySessionDecodesWithItOff() throws {
        let spec = try JSONDecoder().decode(FixtureSpec.self, from: Data(#"{"fakeClaudeTurn":"text"}"#.utf8))
        #expect(spec.fakeClaudeTurn == .text && !spec.turnInEverySession)
        let back = try JSONDecoder().decode(
            FixtureSpec.self, from: JSONEncoder().encode(FixtureSpec(fakeClaudeTurn: .long, turnInEverySession: true)))
        #expect(back.turnInEverySession)
    }

    /// `.long` (#984): past the snapshot budget (earlier items to load), its newest items a run of paragraphs and a tool
    /// turn.
    @Test func aLongFakeTurnLeavesEarlierItemsToLoad() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", fakeClaudeTurn: .long))
        let (snapshot, client, _) = try await Self.rootSnapshot(info, in: fleet)
        #expect(snapshot.hasMore)
        let text = String(describing: snapshot.conversation.items)
        #expect(!text.contains(FixtureSpec.FakeTurn.long.prompt))
        #expect(text.contains("Paragraph \(FixtureSpec.FakeTurn.longParagraphs)."))
        #expect(text.contains("ToolSearch"))
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `.link` (#985): a finished reply holding a non-web Markdown link (a tap asks before it leaves the app).
    @Test func aLinkFakeTurnRepliesWithALink() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", fakeClaudeTurn: .link))
        let (snapshot, client, _) = try await Self.rootSnapshot(info, in: fleet)
        let text = String(describing: snapshot.conversation.items)
        #expect(text.contains(FixtureSpec.FakeTurn.link.prompt))
        #expect(text.contains(FixtureSpec.FakeTurn.linkReply))
        #expect(FixtureSpec.FakeTurn.linkReply.contains("](ftp://"))
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// `.question` (#984): the agent waits on the recorded `AskUserQuestion`; answering it finishes the turn.
    @Test func aQuestionFakeTurnWaitsOnItsQuestionUntilAnswered() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", fakeClaudeTurn: .question))
        let (snapshot, client, events) = try await Self.rootSnapshot(info, in: fleet)
        let request = try #require(snapshot.conversation.pendingRequests.first)
        #expect(request.questions?.first?.question == "Which card layout do you prefer?")
        let answer = QuestionAnswer(question: "Which card layout do you prefer?", answer: "Stacked")
        try await client.respond(to: request.id, decision: .answers([answer]), agent: snapshot.agentID)
        var completed = false
        for await event in events {
            if case .turnCompleted = event.event { completed = true; break }
        }
        #expect(completed)
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// The fixture's root session agent's snapshot and stream, on a fresh local connection the caller closes.
    static func rootSnapshot(
        _ info: FixtureInfo, in fleet: FixtureFleet
    ) async throws -> (ConversationSnapshot, DaemonClient, AsyncStream<AgentStreamEvent>) {
        try await snapshot(info, session: 0, in: fleet)
    }

    /// The fixture's `index`th session agent's snapshot and stream, on a fresh local connection the caller closes.
    static func snapshot(
        _ info: FixtureInfo, session index: Int, in fleet: FixtureFleet
    ) async throws -> (ConversationSnapshot, DaemonClient, AsyncStream<AgentStreamEvent>) {
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        let session = try #require(welcome.snapshot.sessions.first { $0.id.description == info.sessions[index].id })
        let agent = try #require(session.agents.first)
        let (snapshot, events) = try await client.subscribe(agent: agent.id)
        return (snapshot, client, events)
    }

    @Test func fixturesRunSideBySideAndStopAlone() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // Two fleets = two harnesses (parallel runs); both start at once.
        let first = try Self.fleet(root: temp.url)
        let second = try Self.fleet(root: temp.url)
        async let one = first.start(FixtureSpec())
        async let two = second.start(FixtureSpec())
        let (a, b) = try await (one, two)
        #expect(a.id != b.id && a.hostID != b.hostID && a.remotePort != b.remotePort && a.link != b.link)
        #expect(Self.homes(in: temp.url).count == 2)

        #expect(await first.stop(a.id))
        #expect(Self.homes(in: temp.url) == ["pci-\(b.id)"])
        #expect(!(await first.stop(a.id)))
        let paired = try await Self.pairAsTheApp(link: try PairingLink.parse(b.link), in: temp.url)
        #expect(paired == .connected(sessions: 1))
        await second.stopAll()
        #expect(Self.homes(in: temp.url).isEmpty)
        #expect(await second.ids.isEmpty)
    }

    @Test func stopEndsTheDaemonProcess() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec())
        let daemon = try #require(await fleet.daemon(info.id))
        let pid = try #require(await daemon.processIdentifier)
        #expect(await fleet.stop(info.id))
        #expect(!(await daemon.isRunning))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(Self.homes(in: temp.url).isEmpty)
        await daemon.stop()
    }

    /// `remote.status` `listening` entries are `host:port`; the harness reads the bound port from the first.
    @Test func theBoundPortIsReadFromTheFirstListeningEntry() {
        #expect(FixtureDaemon.boundPort(in: ["127.0.0.1:50123", "10.0.0.1:7777"]) == 50123)
        #expect(FixtureDaemon.boundPort(in: ["[::1]:50124"]) == 50124)
        #expect(FixtureDaemon.boundPort(in: []) == nil)
        #expect(FixtureDaemon.boundPort(in: ["127.0.0.1"]) == nil)
        #expect(FixtureDaemon.boundPort(in: ["127.0.0.1:70000"]) == nil)
    }

    @Test func aDaemonThatExitsAtStartupFailsAndLeavesNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let binary = temp.url.appending(path: "exits")
        try FakeExecutable.install("#!/bin/sh\necho 'cannot start' >&2\nexit 3\n", at: binary)
        let fleet = FixtureFleet(binary: binary, homeRoot: temp.url, startupTimeout: TestTiming.beyondTheTimeLimit)
        do {
            _ = try await fleet.start(FixtureSpec())
            Issue.record("start succeeded")
        } catch FixtureError.daemonExited(let log) {
            #expect(log.contains("cannot start"))
        }
        #expect(Self.homes(in: temp.url).isEmpty)
    }

    /// The executable's whole life: port file once listening, a fixture over HTTP, then on the stop signal every
    /// daemon stopped and the port file gone.
    @Test func theCommandServesUntilStoppedThenCleansUp() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let portFile = temp.url.appending(path: "port")
        let command = try HarnessCommand(arguments: [
            "--daemon", try Self.daemon().path, "--port-file", portFile.path, "--home-root", temp.url.path,
        ])
        let (stop, release) = AsyncStream.makeStream(of: Void.self)
        let running = Task { try await command.run { for await _ in stop { return } } }
        defer { release.finish() }
        #expect(await waitFor { FileManager.default.fileExists(atPath: portFile.path) })
        // `<port> <token>\n`: test.sh splits it with `read -r`.
        let contents = try String(contentsOf: portFile, encoding: .utf8)
        #expect(contents.hasSuffix("\n"))
        let fields = contents.split(separator: " ").map { $0.trimmingCharacters(in: .newlines) }
        try #require(fields.count == 2)
        let port = try #require(UInt16(fields[0]))
        let token = try #require(fields.last)
        #expect(token.count == 64)
        var post = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/daemons")!)
        post.httpMethod = "POST"
        let (_, refused) = try await URLSession.shared.data(for: post)
        #expect((refused as? HTTPURLResponse)?.statusCode == 401)
        #expect(Self.homes(in: temp.url).isEmpty)
        post.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: post)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let info = try JSONDecoder().decode(FixtureInfo.self, from: data)
        #expect(Self.homes(in: temp.url) == ["pci-\(info.id)"])

        release.yield()
        try await untilCancelled(running)
        #expect(Self.homes(in: temp.url).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: portFile.path))
    }

    @Test func theCommandFailsWhenItCannotWriteThePortFile() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let command = try HarnessCommand(arguments: [
            "--daemon", try Self.daemon().path, "--port-file", temp.url.appending(path: "missing/port").path,
        ])
        await #expect(throws: (any Error).self) { try await command.run {} }
    }

    /// A daemon that never answers and ignores SIGTERM: the start times out, and the stop escalates to SIGKILL.
    @Test func aDaemonThatHangsTimesOutAndIsKilled() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let binary = temp.url.appending(path: "hangs")
        try FakeExecutable.install("#!/bin/sh\ntrap '' TERM\nwhile :; do sleep 1; done\n", at: binary)
        let daemon = try FixtureDaemon(binary: binary, homeRoot: temp.url)
        do {
            try await daemon.start(timeout: .milliseconds(300))
            Issue.record("start succeeded")
        } catch FixtureError.daemonDidNotStart {}
        let pid = try #require(await daemon.processIdentifier)
        await daemon.stop(grace: .milliseconds(300))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(Self.homes(in: temp.url).isEmpty)
    }

    @Test func theCommandRefusesADaemonThatIsNotExecutable() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let portFile = temp.url.appending(path: "port")
        let command = try HarnessCommand(arguments: ["--daemon", temp.url.appending(path: "missing").path, "--port-file", portFile.path])
        await #expect(throws: HarnessCommand.UsageError.self) { try await command.run {} }
        #expect(!FileManager.default.fileExists(atPath: portFile.path))
    }

    @Test func aFixtureWritesAnIsolatedHome() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let home = temp.url.appending(path: "h")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let bin = temp.url.appending(path: "bin")
        try FixtureDaemon.writeFiles(into: home, hostID: "ui-x", simulatorBin: bin)
        let config = try JSONValue.decode(try Data(contentsOf: home.appending(path: "config.json")))
        #expect(config["remote"]?["enabled"] == .bool(true))
        #expect(config["remote"]?["bind"] == .array([.string("127.0.0.1")]))
        // No port (0 is refused at load, #780): the knob makes the daemon bind one itself, never one the harness found
        // "free" earlier.
        #expect(config["remote"]?["port"] == nil)
        #expect(FixtureDaemon.environment(home: home)["PERCOLATOR_REMOTE_ANY_PORT"] == "1")
        #expect(config["claude"]?["binaryPath"] == .string(home.appending(path: "claude-stub").path))
        #expect(config["codex"]?["binaryPath"]?.stringValue?.hasPrefix("/nonexistent/") == true)
        #expect(config["linkPreviews"]?["generic"] == .bool(false))
        // The low-space reclaim is off: on a small disk it trashes free worktrees right after an archive (#837).
        #expect(config["disk"]?["lowSpace"] == .number(0))
        #expect(try String(contentsOf: home.appending(path: "host.json"), encoding: .utf8) == #"{"id":"ui-x"}"#)
        let environment = FixtureDaemon.environment(home: home)
        for key in ["PERCOLATOR_HOME", "HOME"] { #expect(environment[key] == home.path) }
        for key in ["XCSLOT_HOME", "PERCOLATOR_TERMINAL_SHELL", "PERCOLATOR_FULL_DISK_ACCESS_PROBE", "PERCOLATOR_CLONE_GIT_CONFIG"] {
            #expect(environment[key]?.hasPrefix(home.path + "/") == true, "\(key)")
        }
        #expect(try String(contentsOf: home.appending(path: "clone.gitconfig"), encoding: .utf8).contains("file://\(home.path)/repos/"))
        #expect(FileManager.default.isExecutableFile(atPath: home.appending(path: "claude-stub").path))
        // #294: the fake simulator, never this Mac's simctl or Xcode device frames.
        for key in ["PERCOLATOR_SIMCTL", "PERCOLATOR_SIM_WORKER"] {
            let path = try #require(environment[key], "\(key)")
            #expect(path.hasPrefix(home.path + "/") && FileManager.default.isExecutableFile(atPath: path), "\(key)")
        }
        for key in ["PERCOLATOR_DEVICE_CHROME_ROOT", "PERCOLATOR_DEVICE_TYPES_ROOT"] {
            #expect(environment[key]?.hasPrefix(home.path + "/") == true, "\(key)")
        }
        // Links to scripts written once per harness root (never a fresh executable per fixture), not rewritten by the
        // next fixture.
        let shared = bin.appending(path: "fake-simctl")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: home.appending(path: "fake-simctl").path) == shared.path)
        let written = try FileManager.default.attributesOfItem(atPath: shared.path)[.modificationDate] as? Date
        let other = temp.url.appending(path: "h2")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FixtureDaemon.writeFiles(into: other, hostID: "ui-y", simulatorBin: bin)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: other.appending(path: "fake-sim-worker").path)
                == bin.appending(path: "fake-sim-worker").path)
        #expect(try FileManager.default.attributesOfItem(atPath: shared.path)[.modificationDate] as? Date == written)
    }

    /// #708: `slotJob` puts a running job in the daemon's build/test queue, in the root session's checkout, with a live
    /// timeline holding its lines; the fixture names the job, and a stop ends its owner.
    @Test func aSlotJobRunsInTheRootSessionsQueue() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", slotJob: .init(label: "build", lines: ["Compiling A.swift"])))
        let jobID = try #require(info.slotJobID)
        let daemon = try #require(await fleet.daemon(info.id))
        let owner = try #require(await daemon.slotOwnerPID)
        let (client, _) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        let follow = try await client.followSlots()
        var snapshot = follow.snapshot
        var events = follow.events.makeAsyncIterator()
        while !snapshot.jobs.contains(where: { $0.id == jobID }), let next = await events.next() { snapshot = next }
        let job = try #require(snapshot.jobs.first { $0.id == jobID })
        #expect(job.state == .running)
        #expect(job.label == "build")
        #expect(job.sessionID?.description == info.sessions.first?.id, "the root session's checkout")
        #expect(!snapshot.pools.isEmpty, "the queue card's pools")

        let runs = try await client.slotTimelines()
        let run = try #require(runs.first { $0.jobID == jobID }, "the job's timeline: \(runs.map(\.jobID))")
        #expect(run.label == "build")
        let timeline = try await client.followSlotTimeline(job: jobID).snapshot
        #expect(timeline.lines == ["Compiling A.swift"])
        #expect(!timeline.ended, "the timeline's writer still holds it")
        await client.close()

        #expect(await fleet.stop(info.id))
        #expect(kill(owner, 0) != 0, "the job's owner outlived its fixture")
    }

    @Test func aSlotJobThatCannotBeWrittenFailsToStart() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "not-a-dir")
        try Data().write(to: file)
        #expect(throws: (any Error).self) {
            try FixtureSlotJob.start(slotHome: file, worktree: temp.url.path, project: "app", label: "build", lines: [])
        }
    }

    @Test func aSlotJobWhoseTimelineIsHeldElsewhereFailsToWrite() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let first = try FixtureSlotJob.write(
            slotHome: temp.url, pid: 4242, worktree: temp.url.path, project: "app", label: "build", lines: [], now: Date())
        defer { close(first.lockFD) }
        // Rewind the pool's seq so the next ticket lands on the same, still-locked timeline.
        try "0\n".write(to: temp.url.appending(path: "v1/pools/xcode/seq"), atomically: true, encoding: .utf8)
        #expect(throws: CocoaError.self) {
            _ = try FixtureSlotJob.write(
                slotHome: temp.url, pid: 4242, worktree: temp.url.path, project: "app", label: "build", lines: [], now: Date())
        }
    }

    @Test func aHalfWrittenTimelineIsNotLeftLocked() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let dir = temp.url.appending(path: "v1/live/xcode-1-4242", directoryHint: .isDirectory)
        // A directory where the output file goes: the write after the lock fails.
        try FileManager.default.createDirectory(at: dir.appending(path: "output.0"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) {
            _ = try FixtureSlotJob.write(
                slotHome: temp.url, pid: 4242, worktree: temp.url.path, project: "app", label: "build", lines: [], now: Date())
        }
        let fd = open(dir.appending(path: ".lock").path, O_RDWR | O_CLOEXEC)
        defer { close(fd) }
        #expect(fd >= 0)
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0, "the failed write still holds the timeline's lock")
    }

    @Test func aDroppedSlotJobEndsItsOwner() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        var job: FixtureSlotJob? = try FixtureSlotJob.start(
            slotHome: temp.url, worktree: temp.url.path, project: "app", label: "build", lines: [])
        let owner = try #require(job?.owner)
        job = nil
        #expect(job == nil)
        #expect(await FixtureDaemon.waitForExit(owner, timeout: .seconds(10)), "the dropped job's owner still runs")
    }

    @Test func aFixtureWithoutASlotJobNamesNone() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app"))
        #expect(info.slotJobID == nil)
        #expect(await fleet.daemon(info.id)?.slotOwnerPID == nil)
        #expect(await fleet.stop(info.id))
    }

    /// #294: every fixture daemon lists the fake simulator's devices, never this Mac's.
    @Test func theDaemonListsTheFakeSimulator() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try Self.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app"))
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, _) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        let first = try #require(info.sessions.first)
        let session = try #require(SessionID(string: first.id))
        let response = try await client.request(.simulatorList(SessionTarget(sessionID: session)))
        guard case .simulators(let devices) = response else {
            Issue.record("expected simulators, got \(response)")
            return
        }
        #expect(Set(devices.map(\.udid)) == [FixtureSimulator.booted, FixtureSimulator.off, FixtureSimulator.duo])
        await client.close()
        #expect(await fleet.stop(info.id))
    }

    /// Pairs from `link` through `HostsStore.addHost(link:)` with throwaway storage (as the iOS app under `-UITesting`)
    /// and returns the host's summary once connected.
    @MainActor
    static func pairAsTheApp(link: PairingLink, in directory: URL) async throws -> HostSummary {
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: directory.appending(path: "hosts-\(UUID().uuidString.prefix(6)).json"), secrets: secrets)
        let hosts = HostsStore(registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "UI test", clientKind: .test)
        let connection = try hosts.addHost(link: link)
        await waitUntil {
            if case .connected(let sessions) = connection.summary { return sessions > 0 }
            return false
        }
        let summary = connection.summary
        await hosts.stopAll()
        return summary
    }
}
