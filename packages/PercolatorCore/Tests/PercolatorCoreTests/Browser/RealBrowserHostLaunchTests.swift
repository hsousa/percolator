import Darwin
import Foundation
import Synchronization
import Testing

@testable import PercolatorCore

// Opt-in launch-time checks of the real browser host (#339, spec 2026-11-07 §3): what launching it does to the Mac
// (network destinations, notification permission, background-item notice, frontmost app, App Nap). Same harness and
// opt-in as `RealBrowserHostTests` (build the host first, scripts/browser-host/build.sh):
//   PERCOLATOR_REAL_BROWSER_HOST=1 scripts/test.sh PercolatorCore --filter RealBrowserHostLaunch 2>&1 | xcsift -f toon -E
// Every run passes `--log-net-log=<test temp dir>/net.json --net-log-capture-mode=Everything` to the host; probes are
// `Support/LaunchEffects.swift` (`log show` and `lsappinfo` need no privileges: measured, macOS 27).
// Nested in `RealBrowserHostTests` so its `.serialized` covers both suites: one host of the app under test at a time
// (withHost expects none running when it starts).
extension RealBrowserHostTests {
    @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_REAL_BROWSER_HOST"] == "1"),
           .timeLimit(.minutes(5)))
    struct RealBrowserHostLaunchTests {
        static let bundleID = "dev.percolator.browser-host"
        static let harness = RealBrowserHostTests()

        /// A launch: tab t1 on the test page, ctx up, `settle` more; then the host stopped (net log closed, host log has
        /// the stderr tail). `body` runs before the settle.
        struct Launch {
            var start: Date
            var pids: [pid_t]
            /// Browser host processes of other runs/worktrees/installs alive during the launch (any
            /// `Percolator Browser Host.app/Contents/` process outside this run's scope).
            var foreignHosts: [pid_t]
            /// Strings only this run's lines can hold: the run's temp dir (socket, profile) and the app path under test.
            var markers: [String]
            var port: UInt16
            var netLog: Data?
            var hostLog: String
        }

        /// Any browser host process (of any install) not in `scope`.
        static func foreignHosts(_ scope: RealBrowserHostTests.Scope) -> [pid_t] {
            RealBrowserHostTests.processes { $0.contains(BrowserHostLocation.appName + "/Contents/") && !scope.contains($0) }
        }

        static func launch(settle: Duration, _ body: (RealBrowserHostTests.Host) async throws -> Void = { _ in }) async throws -> Launch {
            let dir = try TempDir()
            defer { dir.remove() }
            let netLog = dir.url.appending(path: "net.json")
            let hostLog = dir.url.appending(path: "browser-host.log")
            let start = Date()
            var pids: Set<pid_t> = []
            var foreign: Set<pid_t> = []
            var port: UInt16 = 0
            var markers = [RealBrowserHostTests.builtApp.path]
            try await harness.withHost(extraArgs: ["--log-net-log=\(netLog.path)", "--net-log-capture-mode=Everything"],
                                       logURL: hostLog) { host in
                port = host.port
                let runDir = host.socket.deletingLastPathComponent().deletingLastPathComponent()  // socket + profile
                markers += [runDir.path, runDir.resolvingSymlinksInPath().path]
                // Every pid seen from before the launch to the end of the settle (short-lived helpers included); other
                // hosts every 500 ms (a `ps` each).
                let done = Atomic(false)
                let snapshots = Task {
                    var seen: Set<pid_t> = []
                    var others = Set(foreignHosts(host.scope))
                    var tick = 0
                    while !done.load(ordering: .acquiring) {
                        seen.formUnion(host.pids())
                        if tick % 10 == 0 { others.formUnion(foreignHosts(host.scope)) }
                        tick += 1
                        do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
                    }
                    return (seen.union(host.pids()), others.union(foreignHosts(host.scope)))
                }
                do {
                    try await host.openTestPage("t1")
                    _ = try await host.event(BrowserHostEventName.ctx, tab: "t1", after: 0)
                    try await body(host)
                    try await Task.sleep(for: settle)
                } catch {
                    done.store(true, ordering: .releasing)
                    _ = await snapshots.value
                    throw error
                }
                done.store(true, ordering: .releasing)
                (pids, foreign) = await snapshots.value
            }
            // withHost returned: client stopped and every host process gone (it expects that), so the net log is final.
            // PERCOLATOR_REAL_BROWSER_HOST_NETLOG=<file>: keep a copy (inspect the events behind a violation).
            if let keep = ProcessInfo.processInfo.environment["PERCOLATOR_REAL_BROWSER_HOST_NETLOG"] {
                try? FileManager.default.removeItem(atPath: keep)
                try? FileManager.default.copyItem(at: netLog, to: URL(fileURLWithPath: keep))
            }
            return Launch(start: start, pids: pids.sorted(), foreignHosts: foreign.subtracting(pids).sorted(),
                          markers: Array(Set(markers)), port: port, netLog: try? Data(contentsOf: netLog),
                          hostLog: (try? String(contentsOf: hostLog, encoding: .utf8)) ?? "")
        }

        // 1
        @Test func launchOpensNoNonLoopbackNetworkDestination() async throws {
            let run = try await Self.launch(settle: .seconds(3))
            let netLog = try #require(run.netLog, "the host wrote no net log: --log-net-log not passed through or not honoured")
            // Not vacuous: the log must show the test page's own loopback load.
            #expect(String(decoding: netLog, as: UTF8.self).contains("127.0.0.1:\(run.port)"),
                    "net log (\(netLog.count) B) doesn't show the loopback page load: capture not working")
            let (violations, routeLookups) = try NetLogScan.scan(inNetLog: netLog)
            // Expected (CEF 156): HostResolver's IPv6 reachability probe, a UDP connect that sends nothing.
            if !routeLookups.isEmpty { print("net log route lookups (UDP connect, no datagram sent): \(routeLookups)") }
            #expect(violations.isEmpty, """
                launch caused non-loopback network traffic: \(violations). Check HostApp switches: \
                --disable-background-networking, --disable-component-update, --disable-features (AsyncDns, MediaRouter, …), \
                --component-updater
                """)
        }

        static let hostNames = ["Percolator Browser Host", bundleID]

        // 2
        @Test func launchRequestsNoNotificationPermission() async throws {
            let run = try await Self.launch(settle: .seconds(2))
            #expect(!run.pids.isEmpty)
            // Visibility guard: the host's LaunchServices check-in names its bundle id on every launch (measured, macOS 27;
            // same guard as RealLaunchAgentTests' signature check). None = `log show` is blind for this run, and an empty
            // usernoted result proves nothing.
            let seen = try await Self.logEntries {
                try await UnifiedLog.entries(processes: [], pids: run.pids, since: run.start, grep: [Self.bundleID])
            }
            print("host lines naming \(Self.bundleID) (visibility guard): \(seen.count)")
            if seen.isEmpty {
                Issue.record("log show saw nothing for this run (host pids \(run.pids)): cannot prove no permission request")
            }
            // usernoted naming the host (bundle id + a code-sign clone path, no pid: `RunAttribution`); the host's own
            // processes talking to it (not grepped for the id: their check-in lines name it).
            let daemon = try await Self.logEntries {
                try await UnifiedLog.entries(processes: ["usernoted"], pids: [], since: run.start, grep: Self.hostNames + run.markers)
            }
            let split = RunAttribution.split(daemon, markers: run.markers, pids: run.pids, names: Self.hostNames,
                                             foreignHosts: run.foreignHosts)
            if !split.unattributed.isEmpty {
                print("""
                    WARNING usernoted lines naming the host while other browser hosts ran (pids \(run.foreignHosts)): \
                    not failed, can't be tied to this run: \(split.unattributed.prefix(10))
                    """)
            }
            let host = try await Self.logEntries {
                try await UnifiedLog.entries(processes: [], pids: run.pids, since: run.start,
                                       grep: ["usernoted", "UserNotification", "usernotifications"])
            }
            let entries = split.failing + host
            #expect(entries.isEmpty, "launch reached usernoted (notification permission): \(entries.prefix(10))")
            #expect(!run.hostLog.contains("notification centre: method not found"),
                    "notification-centre replacement (main.mm BlockNotificationCenter) not active")
            #expect(run.hostLog.contains("activation policy 2"), "host start line missing from the log:\n\(run.hostLog.prefix(2000))")
        }

        // 3
        @Test func launchShowsNoBackgroundNotice() async throws {
            // The cause, checked statically (deterministic): no Dock/app-switcher presence = no background-item notice.
            let plist = LaunchPlist.violations(app: RealBrowserHostTests.builtApp)
            #expect(plist.isEmpty, "host bundle keys: \(plist)")
            let run = try await Self.launch(settle: .seconds(2))
            #expect(!run.pids.isEmpty)
            // Best-effort only: backgroundtaskmanagementd (items, `effectiveItemDisposition…: pid=N`) and
            // BackgroundTaskManagementAgent (posts the "Background Items Added" notice) log most ids `<private>`
            // (measured, macOS 27: every app launch makes the agent log `handleDistributedNotification:
            // bundleIdentifier:<private>`); a `<private>` line without a pid is invisible to this check. Lines naming a
            // run marker / host `pid=N` fail; host bundle id/app name fail unless another host ran (`RunAttribution`).
            let all = try await Self.logEntries {
                try await UnifiedLog.entries(processes: ["backgroundtaskmanagementd", "BackgroundTaskManagementAgent"], pids: [],
                                       since: run.start, grep: [])
            }
            if all.isEmpty {
                print("btm log blind: no backgroundtaskmanagementd/BackgroundTaskManagementAgent line in the window (only the Info.plist check holds)")
            }
            let split = RunAttribution.split(all, markers: run.markers, pids: run.pids, names: Self.hostNames,
                                             foreignHosts: run.foreignHosts)
            if !split.unattributed.isEmpty {
                print("WARNING btm lines naming the host while other hosts ran (pids \(run.foreignHosts)), not failed: \(split.unattributed.prefix(10))")
            }
            let other = all.filter { line in
                !split.failing.contains(line) && !split.unattributed.contains(line)
                    && ["registerItem", "notification", "notice"].contains { line.localizedCaseInsensitiveContains($0) }
            }
            print("btm lines in the window: \(all.count) (<private> ones can't be attributed)")
            if !other.isEmpty { print("btm activity in the window, not attributable to the host (not failed): \(other.prefix(20))") }
            #expect(split.failing.isEmpty, """
                launch registered a background item / notice for \(Self.bundleID) or host pids \(run.pids) \
                (BackgroundTaskManagement). Only lines naming this run, its pids or (no other host running) the host count; \
                <private> lines are invisible: \(split.failing.prefix(10))
                """)
        }

        // 4
        @Test func hostIsNeverFrontmost() async throws {
            let done = Atomic(false)
            let probe = Task { await FrontmostProbe.poll(every: .milliseconds(50)) { done.load(ordering: .acquiring) } }
            let run: Launch
            do {
                run = try await Self.launch(settle: .seconds(1))
            } catch {
                done.store(true, ordering: .releasing)
                _ = await probe.value
                throw error
            }
            done.store(true, ordering: .releasing)
            let seen = await probe.value
            #expect(!seen.isEmpty, "lsappinfo reported no frontmost app at all (no GUI session?): the probe can't see an activation")
            #expect(!seen.contains { $0.hasPrefix(Self.bundleID) }, "the host or a helper became frontmost: \(seen.sorted())")
            #expect(!run.hostLog.contains("UNEXPECTED"), "the host was activated (NSApplicationDidBecomeActive):\n\(run.hostLog.prefix(2000))")
            #expect(run.hostLog.contains("activation policy 2"), "host start line missing from the log:\n\(run.hostLog.prefix(2000))")
        }

        // 5
        @Test func appNapActivityFollowsLiveTabs() async throws {
            let message: Comment = "App Nap activity not held while a browser is live (BrowserRegistry)"
            try await Self.harness.withHost { host in
                let client = host.client
                func held() async throws -> String? {
                    try await client.send(BrowserHostRequest(op: "stats")).result?["activity_held"]
                }
                #expect(try await held() == "0", "activity held with no tab")
                let pid = try #require(host.hostPID())
                try await host.openTestPage("t1")
                #expect(try await held() == "1", message)
                try await host.openTestPage("t2")
                try await client.destroyTab(id: "t1")
                #expect(try await held() == "1", message)
                try await client.destroyTab(id: "t2")
                // Released in OnBeforeClose, after the destroy reply.
                try await host.waitUntil("activity released with the last browser") { try await held() == "0" }
                #expect(host.hostPID() == pid, "same host throughout (no idle relaunch)")
            }
        }

        /// `log show` failing (not the query finding nothing) is reported as such, never as a pass.
        static func logEntries(_ query: () async throws -> [String]) async throws -> [String] {
            do {
                return try await query()
            } catch {
                Issue.record("unified log unreadable, check not done: \(error)")
                throw error
            }
        }
    }
}
