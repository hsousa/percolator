import Darwin
import Foundation
@testable import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUIHarnessKit
import Testing

/// The demo scene (#1182) against the real `percolatord`: the daemon holds the world after the seed (no simulator or
/// browser: those need Xcode and the CEF host; run `percolator-ui-harness demo` by hand for them), and a stop leaves
/// nothing behind.
@Suite(.timeLimit(.minutes(2))) struct DemoSceneTests {
    @Test @MainActor func theSceneSeedsTheWorldIntoTheDaemon() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let world = try DemoWorld.load()
        let fleet = try FixtureFleetTests.fleet(root: temp.url)
        // The checked-in world (`DemoWorld.file`), as `POST /daemons/demo` starts it.
        let info = try await fleet.startDemo(DemoSceneOptions(simulator: false, browser: false))
        #expect(info.sessions.map(\.name) == world.sessions.map(\.name))
        #expect(info.pageURL == nil && info.simulatorUDID == nil)
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        let snapshot = welcome.snapshot

        // Projects, tints, groups.
        #expect(snapshot.projects.map(\.name).sorted() == world.projects.map(\.name).sorted())
        for project in world.projects {
            let added = try #require(snapshot.projects.first { $0.name == project.name })
            #expect(added.settings?.entries[.tint]?.user?.stringValue == project.tint, "\(project.name)")
        }
        let model = SidebarModel(projects: snapshot.projects, sessions: snapshot.sessions, layout: welcome.snapshot.sidebar ?? .init())
        let groups = model.items.compactMap { item -> String? in if case .group(let header) = item { header.name } else { nil } }
        #expect(groups == world.groups.map(\.name))

        // Sessions: names, the child under its parent, waiting asks, unread as the world says.
        let workspaces = Set(snapshot.projects.compactMap(\.workspaceSessionID))
        #expect(workspaces.count == snapshot.projects.count)
        let byName = Dictionary(uniqueKeysWithValues: snapshot.sessions.filter { !workspaces.contains($0.id) }.map { ($0.name, $0) })
        #expect(Set(byName.keys) == Set(world.sessions.map(\.name)))
        let child = try #require(byName["Shame the Snooze Button"])
        #expect(child.parentID == byName["Raise the Honk Limit to 11"]?.id)
        let approval = try #require(child.firstPendingRequest?.request)
        #expect(approval.kind == .approval && approval.tool == "Bash")
        let question = try #require(byName["Lost Pigeon Delivery Limits"]?.firstPendingRequest?.request)
        #expect(question.kind == .question)
        for session in world.sessions where session.turn != nil {
            #expect(byName[session.name]?.unread == (session.unread == true), "\(session.name)")
        }

        // The tool run's transcript, the diff left uncommitted, the terminal's lines.
        let honk = try #require(byName["Raise the Honk Limit to 11"])
        let (conversation, _) = try await client.subscribe(agent: try #require(honk.agents.first).id)
        let reply = try #require(world.session(named: "Raise the Honk Limit to 11")?.turn?.reply)
        let transcript = String(describing: conversation.conversation.items)
        #expect(transcript.contains(reply))
        #expect(transcript.contains("mcp__percolator__simulator_open"))
        guard case .worktree(let path, let branch, _, _) = honk.workspace else { Issue.record("Raise the Honk Limit to 11: no worktree"); return }
        #expect(branch == "raise-the-honk-limit-to-11")
        let engine = try String(contentsOf: URL(fileURLWithPath: path).appending(path: "Sources/HonkEngine.swift"), encoding: .utf8)
        #expect(engine.contains("maxHonk = \(world.goose.maxHonk) // obviously"))
        #expect(honk.effectiveLayout.region(of: .diff) == .side)
        let terminal = try #require(honk.terminals.first)
        let (_, output) = try await client.subscribe(terminal: terminal.id)
        var text = ""
        for await event in output {
            guard case .output(let bytes) = event else { break }
            text += String(decoding: bytes, as: UTF8.self)
            if text.contains(try #require(world.terminal.lines.last)) { break }
        }
        #expect(world.terminal.lines.allSatisfy { text.contains($0) })

        // The build queue: one running, the rest waiting, each in its session's checkout.
        let follow = try await client.followSlots()
        var slots = follow.snapshot
        var events = follow.events.makeAsyncIterator()
        while slots.jobs.count < world.slotJobs.count, let next = await events.next() { slots = next }
        for (jobID, job) in zip(info.slotJobIDs, world.slotJobs) {
            let found = try #require(slots.jobs.first { $0.id == jobID })
            #expect(found.label == job.label)
            #expect(found.state == (job.state == .running ? .running : .waiting))
            #expect(found.sessionID == byName[job.session]?.id, "\(job.label)")
        }
        await client.close()

        // #1213: both providers' catalogs, plans and usage, as the daemon's own probes and the turns report them.
        let providers = try #require(world.providers)
        let claude = try #require(providers.claude)
        let codex = try #require(providers.codex)
        let store = DaemonStore(connector: SocketConnector(socket: await daemon.socket, clientKind: .test))
        store.start()
        let arrived = await waitFor(every: .milliseconds(100)) {
            store.modelCatalogs[.claude]?.map(\.displayName) == claude.models.map(\.displayName)
                && store.modelCatalogs[.codex]?.map(\.displayName) == codex.models.map(\.displayName)
                && store.usage[Account.defaultID]?.sevenDay != nil && store.usage[Account.systemID(for: .codex)]?.sevenDay != nil
                && store.usage[Account.systemID(for: .codex)]?.plan == codex.plan
                && store.sessions.flatMap(\.agents).contains { $0.effective?.model == claude.model }
        }
        #expect(arrived, "catalogs \(store.modelCatalogs.keys), usage \(store.usage.keys)")
        #expect(store.providers.first { $0.id == .codex }?.available == true)
        #expect(store.usage[Account.defaultID]?.sevenDay?.utilization == claude.usage?.sevenDay.utilization)
        #expect(store.usage[Account.systemID(for: .codex)]?.sevenDay?.utilization == codex.usage?.sevenDay.utilization)
        // The running model is the world's, which the catalog names ("Opus 5.5" in the status bar).
        #expect(store.sessions.flatMap(\.agents).allSatisfy { $0.effective?.model == nil || $0.effective?.model == claude.model })
        #expect(claude.models.contains { $0.resolvedModel == claude.model && $0.value != "default" })
        await store.stop()

        // #1195: each remote host is a running daemon named as the world names it, with an invitation on its loopback
        // listener the Mac app pairs from (connected, not an offline `hosts.json` entry).
        let remotes = try #require(info.remotes)
        #expect(remotes.map(\.name) == world.hosts.remotes)
        #expect(!FileManager.default.fileExists(atPath: URL(fileURLWithPath: info.home).appending(path: "hosts.json").path))
        let remoteDaemons = await daemon.demo?.remotes ?? []
        #expect(remoteDaemons.count == world.hosts.remotes.count)
        var remotePIDs: [Int32] = []
        var remoteHomes: [String] = []
        for (remote, fixture) in zip(remotes, remoteDaemons) {
            let link = try PairingLink.parse(remote.link)
            #expect(link.hostName == remote.name)
            #expect(!link.urls.isEmpty && link.urls.allSatisfy { $0.hasPrefix("ws://127.0.0.1:") }, "\(link.urls)")
            #expect(await fixture.isRunning)
            if let pid = await fixture.processIdentifier { remotePIDs.append(pid) }
            remoteHomes.append(await fixture.home.path)
        }
        #expect(Set(remoteHomes).count == remoteHomes.count && !remoteHomes.contains(info.home))

        let owners = await daemon.demo?.slotJobs.map(\.owner.processIdentifier) ?? []
        #expect(owners.count == world.slotJobs.count)
        #expect(await fleet.stop(info.id))
        #expect(!FileManager.default.fileExists(atPath: info.home), "the home outlived the scene")
        for owner in owners { #expect(kill(owner, 0) != 0, "a job's owner outlived the scene") }
        for home in remoteHomes { #expect(!FileManager.default.fileExists(atPath: home), "a remote's home outlived the scene") }
        for pid in remotePIDs { #expect(kill(pid, 0) != 0, "a remote daemon outlived the scene") }
    }

    /// The page is served on loopback and open in its session's tab; the stop ends the server.
    @Test func theBrowserPartOpensThePageInItsSession() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let world = try DemoWorld.load()
        let fleet = try FixtureFleetTests.fleet(root: temp.url)
        let info = try await fleet.startDemo(world, options: DemoSceneOptions(simulator: false, browser: true))
        let url = try #require(info.pageURL)
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        await client.close()
        let session = try #require(welcome.snapshot.sessions.first { $0.name == world.browser.session })
        #expect(session.browserTabs?.map(\.url) == [url])
        let (page, _) = try await URLSession.shared.data(from: try #require(URL(string: url)))
        #expect(String(decoding: page, as: UTF8.self).contains(try #require(world.project(named: "Plant Therapist")?.page?.question)))

        #expect(await fleet.stop(info.id))
        await #expect(throws: (any Error).self) { _ = try await URLSession.shared.data(from: try #require(URL(string: url))) }
    }

    /// A daemon that can't start leaves no home behind.
    @Test func aSceneWhoseDaemonFailsLeavesNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = FixtureFleet(binary: URL(fileURLWithPath: "/usr/bin/false"), homeRoot: temp.url, startupTimeout: .seconds(30))
        await #expect(throws: FixtureError.self) {
            _ = try await fleet.startDemo(try DemoWorld.load(), options: DemoSceneOptions(simulator: false, browser: false))
        }
        #expect(FixtureFleetTests.homes(in: temp.url).isEmpty)
        #expect(await fleet.ids.isEmpty)
    }

    /// `percolator-ui-harness demo`: listens for the stop before seeding (a stop while it seeds waits for it), holds the
    /// scene until the stop, then removes it.
    @Test func theDemoCommandHoldsTheSceneUntilStopped() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let command = try DemoCommand(arguments: [
            "--daemon", try FixtureFleetTests.daemon().path, "--home-root", temp.url.path, "--no-simulator", "--no-browser",
        ])
        let root = temp.url
        let homes = 1 + (try DemoWorld.load().hosts.remotes.count)
        try await command.run {
            // The stop arrives while the scene is still seeding: the remote hosts' daemons are the last things made.
            let seeded = await TerminalProbe.eventually { FixtureFleetTests.homes(in: root).count == homes }
            #expect(seeded, "the scene seeds while the command listens")
        }
        #expect(FixtureFleetTests.homes(in: temp.url).isEmpty)
    }
}
