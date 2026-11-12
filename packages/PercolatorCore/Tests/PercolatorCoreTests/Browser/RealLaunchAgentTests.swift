import Darwin
import Foundation
import Synchronization
import PercolatorClient
import PercolatorProtocol
import Testing

@testable import PercolatorCore

// Opt-in (#339, spec 2026-11-07 §4): the browser host launched by a `percolatord` that runs as a real LaunchAgent in
// this user's gui domain, as installed (the app's agent is an SMAppService one; this is a legacy plist agent with the
// same launchd context: own responsible process, parent launchd). Needs a built debug daemon and the built host:
//   swift build --package-path packages/PercolatorCore --product percolatord
//   scripts/browser-host/build.sh
//   PERCOLATOR_REAL_LAUNCHAGENT=1 scripts/test.sh PercolatorCore --filter RealLaunchAgent 2>&1 | xcsift -f toon -E
// The KeepAlive check (#44, `keepAlive…`) needs only the daemon: add `--filter keepAliveRespawns` to skip the host.
// `PERCOLATOR_DAEMON_PRODUCTS` = the daemon's bin dir (`swift build --show-bin-path`), default `.build/debug`.
// `PERCOLATOR_REAL_LAUNCHAGENT_BTM=1` adds the `sfltool dumpbtm` item comparison (asks for an administrator's password).
// Side effects: `~/Library/LaunchAgents/dev.percolator.test.launchagent.<uuid8>.plist` bootstrapped into gui/<uid>
// (macOS may post a "Background Items Added" notice for it), booted out and removed in every case; daemon copy, host
// clone and PERCOLATOR_HOME under `/tmp/pla-<uuid8>` (short: sun_path), removed. Never ~/.percolator*, never another
// label, never the installed app. Skipped by a plain `scripts/test.sh`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_REAL_LAUNCHAGENT"] == "1"),
       .timeLimit(.minutes(5)))
struct RealLaunchAgentTests {
    static let package = RealBrowserHostTests.repo.appending(path: "packages/PercolatorCore", directoryHint: .isDirectory)
    static let hostBundleID = "dev.percolator.browser-host"

    static var builtDaemon: URL {
        if let products = ProcessInfo.processInfo.environment["PERCOLATOR_DAEMON_PRODUCTS"], !products.isEmpty {
            return URL(fileURLWithPath: products).appending(path: "percolatord")
        }
        return package.appending(path: ".build/debug/percolatord")
    }

    /// A bootstrapped agent: the run's dir (`/tmp/pla-<id>`: `bin/` = daemon copy + host clone, `home/`, the repo).
    struct Agent {
        var fixture: LaunchAgentFixture
        var root: URL
        var daemon: URL
        var app: URL
        var home: URL
        var start: Date

        var hostExecutable: URL { BrowserHostLocation.executable(in: app) }

        func pids() -> [pid_t] { RealLaunchAgentTests.runPIDs(bin: daemon.deletingLastPathComponent()) }

        /// The host executable and its helpers of this run (argv[0] under the cloned app, raw or resolved).
        func hostPIDs() -> Set<pid_t> {
            Set(RealBrowserHostTests.runPIDs(RealBrowserHostTests.scope(app: app)))
        }

        /// The host's main process (argv[0] = its executable; helpers live under `Contents/Frameworks`).
        func hostPID() -> pid_t? {
            let paths = Set([hostExecutable.path, hostExecutable.resolvingSymlinksInPath().path])
            return RealBrowserHostTests.processes { command in paths.contains { command.hasPrefix($0) } }.first
        }
    }

    // 1-3
    @Test func hostLaunchedByTheLaunchAgentDaemonIsItsFunctionalChildWithOnlyBenignSignatureLogAndNoBackgroundItem() async throws {
        guard let daemon = Self.prerequisite() else { return }
        // BTM before anything is loaded (opt-in: sfltool asks for an administrator's password).
        let btmBefore = try await Self.btmSnapshot()

        try await Self.withAgent(daemon: daemon) { agent in
            let server = try await LoopbackHTTPServer.start(RealBrowserHostTests.serve)
            defer { server.stop() }
            let (client, _) = try await Self.connect(agent)
            defer { Task { await client.close() } }
            let repo = try await GitFixture.makeRepository(in: agent.root, name: "repo")
            guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))),
                  let session = project.homeSessionID else {
                Issue.record("project.add gave no project with a home session"); return
            }
            guard case let .browserTab(tab) = try await client.request(.browserOpen(BrowserOpenParams(sessionID: session, url: ""))) else {
                Issue.record("browser.open gave no tab"); return
            }
            // Functional proof: the tab's `browser.tabState` with a context id = the host came up (`ready`) and made
            // the tab (`ctx`), through the LaunchAgent's daemon. Followed from before the launch.
            let context = Mutex<UInt32?>(nil)
            let follow = Task {
                for await event in client.events {
                    if case let .browserTabState(state) = event.event, state.tab.id == tab, let id = state.tab.contextID {
                        context.withLock { $0 = id }
                        return
                    }
                }
            }
            defer { follow.cancel() }
            // Every host/helper pid seen from before the launch to the checks (short-lived helpers included).
            let seenHostPIDs = Mutex<Set<pid_t>>([])
            let sampler = Task {
                while !Task.isCancelled {
                    let now = agent.hostPIDs()
                    seenHostPIDs.withLock { $0.formUnion(now) }
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
                }
            }
            defer { sampler.cancel() }
            // The tab's first request makes the host tab: the daemon launches the host.
            let navigate = try await client.request(.browserNavigate(BrowserNavigateParams(
                tabID: tab, url: "http://127.0.0.1:\(server.port)/index.html")))
            guard case .accepted = navigate else {
                Issue.record("browser.navigate not accepted (host missing next to the daemon?): \(navigate)"); return
            }
            let launched = await RealBrowserHostTests.eventually(timeout: .seconds(15)) { agent.hostPID() != nil }
            let hostPID = try #require(launched ? agent.hostPID() : nil, "no host process of \(agent.app.path) after browser.navigate")
            let functional = await RealBrowserHostTests.eventually(timeout: .seconds(15)) { context.withLock { $0 } != nil }
            var welcomeContext: UInt32?
            if !functional, let second = try? await Self.connect(agent) {
                welcomeContext = second.1.snapshot.sessions.first { $0.id == session }?.browserTabs?.first { $0.id == tab }?.contextID
                await second.0.close()
            }
            #expect(functional || welcomeContext != nil, """
                the host never gave the tab a context (no browser.tabState with contextID, none in a new Welcome): \
                the LaunchAgent-run daemon's host isn't functional
                """)
            print("functional: tab \(tab) context \(context.withLock { $0 }.map(String.init) ?? welcomeContext.map(String.init) ?? "none")")
            try await Task.sleep(for: .seconds(2))  // helpers up, BTM/syspolicy reactions logged
            let job = try #require(await agent.fixture.job(), "the LaunchAgent is not loaded")
            let daemonPID = try #require(job.pid, "launchctl print shows no pid for \(agent.fixture.target)")
            #expect(job.state == "running")
            sampler.cancel()
            let hostPIDs = seenHostPIDs.withLock { $0 }.union(agent.hostPIDs()).union([hostPID])
            let pids = Array(Set(agent.pids()).union(hostPIDs).union([daemonPID])).sorted()

            await Self.expectOnlyBenignSignatureErrors(agent: agent, pids: pids, daemonPID: daemonPID, hostPIDs: hostPIDs, hostPID: hostPID)
            await Self.expectNoBackgroundItemLogged(agent: agent, daemonPID: daemonPID, hostPIDs: pids.filter { $0 != daemonPID })
            await Self.expectNoBackgroundItem(before: btmBefore, label: agent.fixture.label)
            await Self.expectAttributedToTheDaemon(hostPID: hostPID, daemonPID: daemonPID)
        }
    }

    // Cleanup without a host: a fixture bootstrapped, then booted out twice.
    @Test func bootoutIsIdempotentAndLeavesNothing() async throws {
        let label = LaunchAgentFixture.uniqueLabel()
        let root = URL(fileURLWithPath: "/tmp/pla-\(label.suffix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try LaunchAgentFixture(label: label, daemon: URL(fileURLWithPath: "/bin/sleep"), home: root.appending(path: "home"),
                                             arguments: ["120"])
        var pid: pid_t?
        do {
            try await fixture.bootstrap()
            #expect(await RealBrowserHostTests.eventually(timeout: .seconds(5)) { await fixture.job()?.pid != nil }, "agent never ran")
            pid = await fixture.job()?.pid
            #expect(LaunchAgentFixture.listed(label, inList: try await LaunchEffectsTool.run("/bin/launchctl", ["list"]).output))
        } catch {
            _ = try? await fixture.bootout()
            throw error
        }
        #expect(try await fixture.bootout() == true)
        #expect(try await fixture.bootout() == false, "second bootout must be a no-op")
        #expect(await !fixture.isLoaded())
        #expect(!FileManager.default.fileExists(atPath: fixture.plist.path), "plist left in LaunchAgents")
        #expect(!LaunchAgentFixture.listed(label, inList: try await LaunchEffectsTool.run("/bin/launchctl", ["list"]).output))
        if let pid {
            let gone = await RealBrowserHostTests.eventually(timeout: .seconds(5)) { kill(pid, 0) != 0 }
            #expect(gone, "agent process \(pid) still running after bootout")
            if !gone { kill(pid, SIGKILL) }
        }
    }

    // #44: the app agent's KeepAlive policy (`LaunchAgentFixture.keepAlivePolicy`, equal to `embed-daemon.sh`) under real
    // launchd. A SIGKILLed daemon is respawned and a reconnect resyncs persisted state from `Welcome`; a SIGTERMed one
    // (bounded stop, exit 0) stays stopped. Daemon only, no host. Fails (does not skip) when launchd never respawns: on
    // the dev Mac in #76 launchd started no RunAtLoad/KeepAlive job at all, which is the thing this checks.
    @Test func keepAliveRespawnsAKilledDaemonWithItsStateAndLeavesACleanStopStopped() async throws {
        guard let daemon = Self.daemonPrerequisite() else { return }
        try await Self.withAgent(daemon: daemon, app: nil, keepAlive: true) { agent in
            let (client, welcome) = try await Self.connect(agent)
            let repo = try await GitFixture.makeRepository(in: agent.root, name: "repo")
            guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))),
                  let session = project.homeSessionID else {
                await client.close()
                Issue.record("project.add gave no project with a home session"); return
            }
            await client.close()
            let killed = try #require(await agent.fixture.job()?.pid, "job not running after connect")

            kill(killed, SIGKILL)
            let respawned = await RealBrowserHostTests.eventually(timeout: .seconds(20)) {
                await agent.fixture.job()?.pid.map { $0 != killed } == true
            }
            let afterKill = await agent.fixture.printInfo().output
            try #require(respawned, "launchd did not respawn the SIGKILLed daemon (KeepAlive {SuccessfulExit: false}):\n\(afterKill)")
            let (client2, welcome2) = try await Self.connect(agent)
            await client2.close()
            #expect(welcome2.hostID == welcome.hostID)
            #expect(welcome2.epoch != nil && welcome2.epoch != welcome.epoch, "a new daemon run must announce a new epoch")
            #expect(welcome2.snapshot.projects.contains { $0.id == project.id }, "project lost across the respawn")
            #expect(welcome2.snapshot.sessions.contains { $0.id == session }, "home session lost across the respawn")

            let running = try #require(await agent.fixture.job()?.pid)
            kill(running, SIGTERM)
            let stopped = await RealBrowserHostTests.eventually(timeout: .seconds(15)) { await agent.fixture.job()?.pid == nil }
            try #require(stopped, "SIGTERMed daemon \(running) still running")
            // ThrottleInterval (2 s) + margin: a respawn launchd meant to do would have happened by now.
            try await Task.sleep(for: .seconds(5))
            let job = await agent.fixture.job()
            #expect(job?.pid == nil, "launchd respawned a daemon that exited 0 after SIGTERM: \(String(describing: job))")
            #expect(await agent.fixture.printInfo().output.contains("last exit code = 0"), "SIGTERM stop did not exit 0")
        }
    }

    // MARK: Checks

    /// 1. Code signing. `-67030` from the host is known-benign (`SignatureLog`: Chromium's `process_requirement.cc`
    /// check, one securityd `security_exception` line per run, CEF spike 3697b30 results.md row 10; measured again
    /// 2026-11-07 under this agent: 1 line, from the host's main process, right after `LSCopyDefaultApplicationURLForURL`
    /// + a `com.apple.CodeSigningHelper` call, `codesign --verify --deep --strict` passing). So this verifies it stays
    /// that: none from the daemon, none from a pid that isn't this run's host/helpers, at most
    /// `SignatureLog.benignHostBound`, no other signature error; and the host is functional (the caller's context check:
    /// a -67030 with a dead host fails there). Plus syspolicyd/amfid/taskgated/kernel lines naming this run. Covers only
    /// what the unified log shows; observed lines are printed so a CEF bump that changes them is visible.
    static func expectOnlyBenignSignatureErrors(agent: Agent, pids: [pid_t], daemonPID: pid_t, hostPIDs: Set<pid_t>, hostPID: pid_t) async {
        let codes = [SignatureLog.benignCode, "Code Signature Invalid", "CSSMERR_TP_NOT_TRUSTED"]
        do {
            // Not vacuous: the host's LaunchServices check-in names its bundle id on every launch.
            let seen = try await UnifiedLog.entries(processes: [], pids: [hostPID], since: agent.start, grep: [hostBundleID])
            #expect(!seen.isEmpty, "unified log shows nothing of host pid \(hostPID): the signature check can't see it")
            let own = try await UnifiedLog.entries(processes: [], pids: pids, since: agent.start, grep: codes)
            // The query is scoped to this run's pids (daemon + everything under its bin dir), so on a real run the
            // "foreign pid" rule can only trip for a run process outside the host scope (none exist today) or an
            // unparseable line; it is defended by the always-on `SignatureLog` unit tests, not by this run.
            let verdict = SignatureLog.classify(lines: own, daemonPID: daemonPID, hostPIDs: hostPIDs)
            let benignPIDs = Set(verdict.benign.compactMap(SignatureLog.pid(ofLine:))).sorted()
            print("""
                -67030 (known-benign, bound \(SignatureLog.benignHostBound)): \(verdict.benign.count) host line(s), pids \(benignPIDs) \
                (daemon \(daemonPID), host \(hostPID), host/helpers \(hostPIDs.sorted())): \(verdict.benign.prefix(5))
                """)
            #expect(verdict.failures.isEmpty, "signature errors beyond the known-benign host -67030: \(verdict.failures.prefix(10))")
            // Scoped to this run: its unique `pla-<id>` dir (daemon copy, host clone) or its pids. A bare
            // "percolatord"/"Percolator Browser Host" would also match another worktree's host or Percolator Dev.
            let marker = agent.root.lastPathComponent
            let system = try await UnifiedLog.entries(processes: ["syspolicyd", "amfid", "taskgated", "kernel"], pids: [],
                                                since: agent.start, grep: codes)
            let naming = system.filter { line in
                line.contains(marker) || pids.contains { UnifiedLog.line(line, namesPID: $0) || line.contains("[\($0)]") }
            }
            let other = system.filter { !naming.contains($0) }
            if !other.isEmpty { print("signature errors in the window, not naming this run (not failed): \(other.prefix(10))") }
            #expect(naming.isEmpty, "code signature errors naming the daemon/host: \(naming.prefix(10))")
        } catch {
            Issue.record("unified log unreadable, signature check not done: \(error)")
        }
    }

    /// `sfltool dumpbtm` before/after, only with `PERCOLATOR_REAL_LAUNCHAGENT_BTM=1`: it asks authd for an administrator
    /// right, so it puts up a password dialog (measured, macOS 27: blocked in `AuthorizationCopyRights` until answered;
    /// it can pass silently while an earlier authorization is cached). Without it the item comparison is skipped,
    /// printed as such; `expectNoBackgroundItemLogged` still runs. 120 s for the person to answer, then SIGTERM.
    static let btmOptIn = ProcessInfo.processInfo.environment["PERCOLATOR_REAL_LAUNCHAGENT_BTM"] == "1"

    static func btmDump() async throws -> [BTMSnapshot.Item]? {
        let dump = try await LaunchEffectsTool.run("/usr/bin/sfltool", ["dumpbtm"], timeout: .seconds(120))
        guard dump.status == 0 else {
            Issue.record("sfltool dumpbtm exited \(dump.status) (15 = no answer to the auth dialog): \(dump.error.prefix(300))")
            return nil
        }
        return BTMSnapshot.items(sfltoolDump: dump.output)
    }

    static func btmSnapshot() async throws -> Set<String>? {
        guard btmOptIn else {
            print("""
                BTM item comparison SKIPPED: sfltool dumpbtm needs an administrator's authorization (password dialog); \
                set PERCOLATOR_REAL_LAUNCHAGENT_BTM=1 to run it. Covered without it: btm unified-log lines naming the host.
                """)
            return nil
        }
        guard let items = try await btmDump() else { return nil }
        if items.isEmpty { Issue.record("sfltool dumpbtm listed no item at all: format changed, the BTM comparison sees nothing") }
        return Set(items.map(\.key))
    }

    /// 2a. backgroundtaskmanagementd / BackgroundTaskManagementAgent lines in the launch window, scoped to this run:
    /// - own agent (expected, the guard): the unique label or the daemon's `pid=N`. BTM evaluates the test's legacy
    ///   agent at bootstrap (`effectiveItemDisposition: … type=legacy agent, url=…/LaunchAgents/<label>.plist`, with
    ///   `BTMConfigLabel`; measured in both real runs with the daemon, 2026-11-07). None = the log query is blind: fails.
    /// - the host (fails): a host/helper `pid=N` or the run's host clone path (`pla-<id>/bin/Percolator Browser Host.app`).
    /// - the host's bundle id or app name without a run marker: printed loudly, not failed (another worktree's host or
    ///   an install can log those; btm prints most ids `<private>`).
    static func expectNoBackgroundItemLogged(agent: Agent, daemonPID: pid_t, hostPIDs: [pid_t]) async {
        let label = agent.fixture.label
        let hostClone = agent.root.lastPathComponent + "/bin/" + BrowserHostLocation.appName
        let names = ["Percolator Browser Host", hostBundleID]
        do {
            let entries = try await UnifiedLog.entries(
                processes: ["backgroundtaskmanagementd", "BackgroundTaskManagementAgent"], pids: [], since: agent.start,
                grep: [label, agent.root.lastPathComponent, "pid=\(daemonPID)"] + names + hostPIDs.map { "pid=\($0)" }
                    + ["registerItem", "notification", "notice"])
            let host = entries.filter { line in line.contains(hostClone) || hostPIDs.contains { UnifiedLog.line(line, namesPID: $0) } }
            let own = entries.filter { line in !host.contains(line) && (line.contains(label) || UnifiedLog.line(line, namesPID: daemonPID)) }
            let named = entries.filter { line in !host.contains(line) && !own.contains(line) && names.contains { line.localizedCaseInsensitiveContains($0) } }
            let other = entries.filter { !host.contains($0) && !own.contains($0) && !named.contains($0) }
            print("btm lines for this run's own agent (expected, guard): \(own.count)")
            if !named.isEmpty { print("WARNING btm lines naming the host bundle id/app but not this run (not failed): \(named.prefix(10))") }
            if !other.isEmpty { print("btm activity in the window, not naming this run (not failed): \(other.prefix(20))") }
            if own.isEmpty {
                Issue.record("btm log blind: saw no btm line for this run (label \(label) or pid=\(daemonPID)); the host check can't see btm")
            }
            #expect(host.isEmpty, "btm registered/noticed this run's host (pids \(hostPIDs)) under the LaunchAgent daemon: \(host.prefix(10))")
        } catch {
            Issue.record("unified log unreadable, btm log check not done: \(error)")
        }
    }

    /// 2b. No Background Item beyond the test agent's own (its plist item and the developer item BTM files it under).
    static func expectNoBackgroundItem(before: Set<String>?, label: String) async {
        guard let before else {
            if btmOptIn { Issue.record("BTM comparison not done: no snapshot before the launch") }
            return
        }
        guard let items = try? await btmDump() else { return }
        let ownSeen = items.contains { [$0.identifier, $0.url ?? ""].contains { $0.contains(label) } }
        print("BTM: the test agent's own item \(ownSeen ? "is listed" : "is not listed (yet)") after the launch")
        let added = BTMSnapshot.unexplained(before: before, after: items, excusing: label)
        #expect(added.isEmpty, "the daemon/host added background items: \(added) (LSBackgroundOnly host, no SMAppService call)")
    }

    /// 3. The host is the daemon's child (posix_spawn, no `responsibility_spawnattrs_setdisclaim`), so the system holds
    /// the LaunchAgent's daemon responsible for it; the daemon is launchd's child and its own responsible process; the
    /// Percolator Mac app (if running) is no ancestor. `launchctl print` lists only the job's pid (no process tree): the
    /// host shows up under the agent only through `ps` parentage and responsibility.
    static func expectAttributedToTheDaemon(hostPID: pid_t, daemonPID: pid_t) async {
        let ps = (try? await LaunchEffectsTool.run("/bin/ps", ["-o", "ppid=,pid=,comm=", "-p", "\(hostPID)"]).output) ?? ""
        let host = ResponsibleProcess.parse(psOutput: ps).first
        #expect(host?.ppid == daemonPID, "host \(hostPID) parent is \(host.map { String($0.ppid) } ?? "unknown"), not percolatord \(daemonPID)")
        let rows = await ResponsibleProcess.snapshot()
        let chain = ResponsibleProcess.ancestors(of: hostPID, in: rows)
        #expect(chain == [daemonPID, 1], "host ancestry \(chain): expected percolatord \(daemonPID) under launchd")
        let apps = RealBrowserHostTests.processes { command in
            ["/Percolator.app/Contents/MacOS/", "/Percolator Dev.app/Contents/MacOS/"].contains { command.contains($0) }
        }
        let appAncestors = chain.filter(apps.contains)
        #expect(appAncestors.isEmpty, "the Percolator app \(appAncestors) is an ancestor of the host")
        guard let responsible = ResponsibleProcess.responsiblePID(of: hostPID) else {
            Issue.record("responsibility SPI unavailable: responsible-process check not done (parentage checked only)")
            return
        }
        #expect(responsible == daemonPID, "host is attributed to \(responsible) instead of percolatord (\(daemonPID))")
        #expect(!apps.contains(responsible), "host is attributed to the Percolator app \(responsible)")
        #expect(ResponsibleProcess.responsiblePID(of: daemonPID) == daemonPID,
                "percolatord \(daemonPID) isn't its own responsible process: not running as a launchd job")
    }

    // MARK: Harness

    /// The built daemon, or nil after printing why the suite can't run (daemon or host not built).
    static func prerequisite() -> URL? {
        guard let daemon = daemonPrerequisite() else { return nil }
        guard FileManager.default.isExecutableFile(atPath: BrowserHostLocation.executable(in: RealBrowserHostTests.builtApp).path) else {
            print("RealLaunchAgent SKIPPED: no host at \(RealBrowserHostTests.builtApp.path): scripts/browser-host/build.sh")
            return nil
        }
        return daemon
    }

    /// The built daemon, or nil after printing why (not built).
    static func daemonPrerequisite() -> URL? {
        let daemon = builtDaemon
        guard FileManager.default.isExecutableFile(atPath: daemon.path) else {
            print("RealLaunchAgent SKIPPED: no daemon at \(daemon.path): swift build --package-path packages/PercolatorCore --product percolatord")
            return nil
        }
        let modified = (try? daemon.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        print("RealLaunchAgent: daemon \(daemon.path) built \(modified)")
        return daemon
    }

    /// Bootstraps an agent running a copy of `daemon` (next to a clone of the built host unless `app` is nil, where
    /// `BundledExecutable.candidateDirectories()` finds it), runs `body`, then ALWAYS boots it out (also on throw or a
    /// tripped time limit), waits for every process of the run to exit, SIGKILLs and reports leftovers (this run's only),
    /// removes the run dir, and expects the label gone from `launchctl list`.
    /// `app`, `launchctl`, `agentsDirectory`: seams for the always-on teardown test (`LaunchEffectsTests`, scripted
    /// launchctl, temp agents dir); defaults = the built host, `/bin/launchctl`, `~/Library/LaunchAgents`.
    static func withAgent(daemon: URL, app source: URL? = RealBrowserHostTests.builtApp, keepAlive: Bool = false,
                          launchctl: String = "/bin/launchctl", agentsDirectory: URL? = nil, _ body: (Agent) async throws -> Void) async throws {
        let label = LaunchAgentFixture.uniqueLabel()
        let root = URL(fileURLWithPath: "/tmp/pla-\(label.suffix(8))", isDirectory: true)
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        let daemonCopy = bin.appending(path: "percolatord")
        let app = bin.appending(path: BrowserHostLocation.appName, directoryHint: .isDirectory)
        let others = await LaunchAgentFixture.testLabels()
        if !others.isEmpty { print("other dev.percolator.test agents loaded (not touched): \(others)") }
        var fixture: LaunchAgentFixture?
        var thrown: (any Error)?
        do {
            // Hard links, not clones: a new executable file waits for its own Gatekeeper scan (#458, #460). A clone only
            // where no link can be made (another volume; a SIP-protected system binary standing in for the daemon).
            for (from, to) in [(daemon, daemonCopy)] + (source.map { [($0, app)] } ?? []) {
                do {
                    try FileManager.default.linkItem(at: from, to: to)
                } catch {
                    try? FileManager.default.removeItem(at: to) // a bundle linked halfway
                    try RealBrowserHostTests.run("/bin/cp", ["-c", "-R", from.path, to.path]) // not-an-executable: fallback
                }
            }
            for socket in [PercolatorPaths(root: home).socket, home.appending(path: "run/browser-host.sock")] {
                try #require(socket.path.utf8.count <= PercolatorHome.maxSocketPathBytes,
                             "socket path \(socket.path) over \(PercolatorHome.maxSocketPathBytes) bytes")
            }
            let made = try agentsDirectory.map {
                try LaunchAgentFixture(label: label, daemon: daemonCopy, home: home, keepAlive: keepAlive, agentsDirectory: $0,
                                   launchctl: launchctl)
            } ?? LaunchAgentFixture(label: label, daemon: daemonCopy, home: home, keepAlive: keepAlive, launchctl: launchctl)
            fixture = made
            let agent = Agent(fixture: made, root: root, daemon: daemonCopy, app: app, home: home, start: Date())
            try await made.bootstrap()
            try await body(agent)
        } catch {
            thrown = error
        }
        let loaded = fixture
        // Detached: a tripped time limit cancels the test task; the teardown must still run.
        let (bootoutError, leftovers) = await Task.detached { () -> ((any Error)?, [pid_t]) in
            var bootoutError: (any Error)?
            do { try await loaded?.bootout() } catch { bootoutError = error }
            _ = await RealBrowserHostTests.eventually(timeout: .seconds(10)) { runPIDs(bin: bin).isEmpty }
            let left = runPIDs(bin: bin)
            for pid in left { kill(pid, SIGKILL) }
            // Once more after the kills: a bootout that failed while its processes hung can succeed now.
            if let loaded, await loaded.isLoaded() || FileManager.default.fileExists(atPath: loaded.plist.path) {
                do {
                    try await loaded.bootout()
                } catch {
                    bootoutError = bootoutError ?? error
                }
            }
            return (bootoutError, left)
        }.value
        if let bootoutError { Issue.record("bootout failed: \(bootoutError)") }
        #expect(leftovers.isEmpty, "daemon/host processes of this run left after bootout (SIGKILLed): \(leftovers)")
        if thrown != nil || !leftovers.isEmpty || ProcessInfo.processInfo.environment["PERCOLATOR_REAL_LAUNCHAGENT_LOG"] != nil {
            for log in [root.appending(path: "agent-stderr.log"), home.appending(path: "logs/browser-host.log")] {
                if let text = try? String(contentsOf: log, encoding: .utf8) { print("\(log.lastPathComponent):\n\(text.suffix(4000))") }
            }
        }
        try? FileManager.default.removeItem(at: root)
        let list = (try? await LaunchEffectsTool.run("/bin/launchctl", ["list"]).output) ?? ""
        #expect(!LaunchAgentFixture.listed(label, inList: list), "\(label) still in launchctl list")
        #expect(fixture.map { !FileManager.default.fileExists(atPath: $0.plist.path) } ?? true, "plist left in ~/Library/LaunchAgents")
        if let thrown { throw thrown }
    }

    /// This run's daemon, host and helper processes (argv[0] under the run's bin dir, raw or resolved).
    static func runPIDs(bin: URL) -> [pid_t] {
        let prefixes = Set([bin.path, bin.resolvingSymlinksInPath().path]).map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        return RealBrowserHostTests.processes { command in prefixes.contains { command.hasPrefix($0) } }
    }

    /// Connects to the agent's socket (inside its PERCOLATOR_HOME only); fails early if the job stops running.
    static func connect(_ agent: Agent) async throws -> (DaemonClient, Welcome) {
        let socket = PercolatorPaths(root: agent.home).socket
        let deadline = ContinuousClock.now + .seconds(20)
        var ran = false
        while true {
            do {
                return try await DaemonClient.connect(socketPath: socket, clientKind: .test)
            } catch {
                let job = await agent.fixture.job()
                let exited = ran && job?.pid == nil
                ran = ran || job?.pid != nil
                if ContinuousClock.now >= deadline || exited {
                    let stderr = (try? String(contentsOf: agent.root.appending(path: "agent-stderr.log"), encoding: .utf8)) ?? ""
                    throw LaunchAgentFixture.Failed(description: """
                        no daemon on \(socket.path) (job \(String(describing: job))): \(error); stderr: \(stderr.suffix(2000))
                        """)
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}
