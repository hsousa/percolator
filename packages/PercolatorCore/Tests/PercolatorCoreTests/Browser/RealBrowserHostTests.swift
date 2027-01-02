import CoreGraphics
import Darwin
import Foundation
import PercolatorProtocol
import Synchronization
import Testing

@testable import PercolatorCore

// Opt-in real browser host (#322): drives the built `helpers/browser-host/out/Percolator Browser Host.app` through
// `BrowserHostClient` + `UnixSocketHostLauncher`. Build it first (scripts/browser-host/build.sh, which also signs), then:
//   PERCOLATOR_REAL_BROWSER_HOST=1 scripts/test.sh PercolatorCore --filter RealBrowserHost 2>&1 | xcsift -f toon -E
// Each test uses a temp /tmp dir (socket run dir + profile, never ~/.percolator*), serves helpers/browser-host/tests/page
// from a `LoopbackHTTPServer`, and always stops the client and SIGKILLs this run's leftovers (command line holds the app
// path under test or the run's socket path; never another run's host), then expects none. Skipped by a plain `scripts/test.sh`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_REAL_BROWSER_HOST"] == "1"),
       .timeLimit(.minutes(5)))
struct RealBrowserHostTests {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let builtApp = repo.appending(path: "helpers/browser-host/out/Percolator Browser Host.app", directoryHint: .isDirectory)
    static let page = repo.appending(path: "helpers/browser-host/tests/page", directoryHint: .isDirectory)
    static let title = "Percolator Browser Host Test"

    // 1
    @Test func readyThenTabGetsContextAndTitle() async throws {
        try await withHost { host in
            let mark = host.mark
            try await host.client.createTab(id: "t1", url: host.url("/index.html"), width: 801, height: 601)
            let ctx = try await host.event(BrowserHostEventName.ctx, tab: "t1", after: mark)
            #expect(Int(ctx.data["id"] ?? "") ?? 0 != 0)
            _ = try await host.event(BrowserHostEventName.title, tab: "t1", after: mark) { $0.data["title"] == Self.title }
            #expect(host.events.contains { $0.event == BrowserHostEventName.ready })
            #expect(await host.client.status == .running)
        }
    }

    // 2
    @Test func cdpEvaluatesOnePlusOne() async throws {
        try await withHost { host in
            try await host.openTestPage("t1")
            #expect(try await host.evaluate("t1", "1+1") as? Int == 2)
        }
    }

    // 3
    @Test func pagePolicyBlocksPopupsAndDownloads() async throws {
        try await withHost { host in
            try await host.openTestPage("t1")
            let client = host.client
            // ADR 0024: the host loads the private address an agent asks for (no site approval since #1240).
            let agentLoopback = await hostError { try await client.navigate(tab: "t1", url: host.url("/index.html?agent"), origin: .agent) }
            #expect(agentLoopback == nil)
            for origin in [BrowserNavigationOrigin.agent, .person] {
                let file = await hostError { try await client.navigate(tab: "t1", url: "file://server/etc/hosts", origin: origin) }
                #expect(file == .blocked("scheme"), "file: for \(origin)")
                let linkLocal = await hostError { try await client.navigate(tab: "t1", url: "http://169.254.169.254/", origin: origin) }
                #expect(linkLocal == .blocked("link-local"), "link-local for \(origin)")
            }
            var mark = host.mark
            let person = host.url("/index.html?person")
            try await client.navigate(tab: "t1", url: person, origin: .person)
            _ = try await host.event(BrowserHostEventName.url, tab: "t1", after: mark) { $0.data["url"] == person }
            _ = try await host.event(BrowserHostEventName.loading, tab: "t1", after: mark) { $0.data["loading"] == "false" }

            let pid = try #require(host.hostPID())
            let windows = Self.windowCount(pid: pid)
            #expect(windows >= 1, "the tab's shadow window is listed")
            mark = host.mark
            _ = try await host.evaluate("t1", "document.getElementById('popup').click()", userGesture: true)
            let popup = try await host.event(BrowserHostEventName.popup, tab: "t1", after: mark)
            #expect(popup.data["url"]?.hasSuffix("/popup.html") == true)
            #expect(popup.data["origin"] == "agent") // `evaluate` is cdp: the agent drives the tab
            // Hovering the link reports its URL (the viewer's status bar), leaving it clears it.
            let center = try #require(try await host.evaluate("t1", """
                (() => { const r = document.getElementById('popup').getBoundingClientRect();
                         return [r.x + r.width / 2, r.y + r.height / 2]; })()
                """) as? [Double])
            mark = host.mark
            _ = try await client.send(.input(tab: "t1", .mouse(try .init(phase: .move, x: center[0], y: center[1]))))
            _ = try await host.event(BrowserHostEventName.status, tab: "t1", after: mark) { $0.data["url"]?.hasSuffix("/popup.html") == true }
            mark = host.mark
            _ = try await client.send(.input(tab: "t1", .mouse(try .init(phase: .move, x: 1, y: 1))))
            _ = try await host.event(BrowserHostEventName.status, tab: "t1", after: mark) { $0.data["url"] == "" }
            try await Task.sleep(for: .seconds(1))
            #expect(Self.windowCount(pid: pid) == windows, "no extra window for the popup")

            mark = host.mark
            _ = try await host.evaluate("t1", "document.getElementById('download').click()", userGesture: true)
            let download = try await host.event(BrowserHostEventName.downloadCancelled, tab: "t1", after: mark)
            #expect(download.data["url"]?.hasSuffix("/download.txt") == true)
        }
    }

    // 4 + replay origin
    @Test func killedHostRelaunchesAndReplaysTabsWithTheirOrigin() async throws {
        try await withHost { host in
            let client = host.client
            try await host.openTestPage("t1")
            try await host.openTestPage("t2")
            #expect(try await host.evaluate("t2", "1") as? Int == 1) // cdp: t2 is agent now, on a loopback URL
            try await client.createTab(id: "t3", url: "", width: 400, height: 300, origin: .agent)
            #expect(await client.tabs.map(\.origin) == [.person, .agent, .agent])
            let first = try #require(host.hostPID())

            let mark = host.mark
            #expect(kill(first, SIGKILL) == 0)
            #expect(await Self.eventually { await client.status == .restarting })
            _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.hello))
            let second = try #require(host.hostPID())
            #expect(second != first)
            _ = try await host.event(BrowserHostEventName.title, tab: "t1", after: mark) { $0.data["title"] == Self.title }
            // A replay carries no authorization (ADR 0024): the agent tab on loopback is refused and dropped; the blank
            // agent tab stays.
            let dropped = try await host.event(BrowserHostEventName.tabDropped, tab: "t2", after: mark)
            #expect(dropped.data["reason"] == "blocked")
            #expect(dropped.data["message"] == "local-network")
            #expect(await client.tabs.map(\.id) == ["t1", "t3"])
            #expect(await client.tabs.map(\.origin) == [.person, .agent])
            let stats = try await client.send(BrowserHostRequest(op: "stats"))
            #expect(stats.result?["tabs"] == "2", "\(stats)")
            #expect(try await host.evaluate("t1", "document.title") as? String == Self.title)
        }
    }

    // 5
    @Test func staleHostIsReplacedOnlyWithNoTabLive() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        // Hard links to the built bundle, never a clone or copy: a new executable file waits for its own Gatekeeper scan
        // (seconds for this bundle) and under load that scan may never answer (#458, #460). Only Info.plist is the
        // test's own file: the "update" bumps its CFBundleVersion (the executable's mtime is the shared build's).
        let app = dir.url.appending(path: BrowserHostLocation.appName, directoryHint: .isDirectory)
        try FileManager.default.linkItem(at: Self.builtApp, to: app)
        let plist = app.appending(path: "Contents/Info.plist")
        let info = try Data(contentsOf: plist)
        try FileManager.default.removeItem(at: plist)
        try info.write(to: plist)
        let current = try #require(BrowserHostLocation.build(of: app))
        // The production provider: the bundle re-read at each staleness decision (an update under a running daemon).
        try await withHost(app: app, bundledBuild: BrowserHostLocation.buildProvider(of: app)) { host in
            let client = host.client
            try await host.openTestPage("t1")
            let hello = try await client.send(BrowserHostRequest(op: BrowserHostOp.hello))
            #expect(hello.result?["build"] == current)
            #expect(await client.isStale == false)
            let staleHost = try #require(host.hostPID())

            try Self.bumpBundleVersion(plist) // "updated" bundle
            let newer = try #require(BrowserHostLocation.build(of: app))
            #expect(newer != current)
            #expect(await client.isStale)
            _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.hello))
            #expect(host.hostPID() == staleHost, "a tab is live: not replaced")

            try await client.destroyTab(id: "t1")
            let replaced = try await client.send(BrowserHostRequest(op: BrowserHostOp.hello))
            #expect(replaced.result?["build"] == newer)
            #expect(await client.isStale == false)
            let second = try #require(host.hostPID())
            #expect(second != staleHost)
            #expect(kill(staleHost, 0) != 0, "the stale host is gone")
            _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.hello))
            #expect(host.hostPID() == second, "the new build is kept: no self-replacement")
        }
    }

    // 6
    @Test func socketIsPrivateOwnedOnceAndRemovedOnStop() async throws {
        var socketPath = ""
        try await withHost { host in
            socketPath = host.socket.path
            try await host.openTestPage("t1")
            #expect(Self.mode(host.socket.path) == 0o600)
            #expect(Self.mode(host.socket.deletingLastPathComponent().path) == 0o700)
            let fd = try #require(Self.rawConnect(host.socket.path))
            defer { close(fd) }
            // A second connection pends as the media candidate (#317); a wrong token closes it at once: no second owner.
            let wrongAuth = Array(("{\"id\":0,\"op\":\"auth\",\"args\":{\"token\":\"" + String(repeating: "0", count: 64) + "\"}}\n").utf8)
            #expect(write(fd, wrongAuth, wrongAuth.count) == wrongAuth.count)
            #expect(Self.closedByPeer(fd, within: .seconds(3)), "a second connection with a wrong token is closed")
            // A second launcher on the live socket (#341): leaves it alone, spawns nothing, ends "already running".
            let other = try TempDir()
            defer { other.remove() }
            let second = UnixSocketHostLauncher(appURL: Self.builtApp, socketURL: host.socket,
                                                profileURL: other.url.appending(path: "profile", directoryHint: .isDirectory),
                                                connectTimeout: .milliseconds(500))
            await #expect(throws: BrowserHostError.unavailable("host already running")) { _ = try await second.launch() }
            #expect(Self.mode(host.socket.path) == 0o600, "the live socket is kept")
            #expect(try await host.evaluate("t1", "1+1") as? Int == 2, "the owner connection is unaffected")

            await host.client.stop()
            #expect(!FileManager.default.fileExists(atPath: host.socket.path), "socket removed on stop")
            #expect(await Self.eventually { host.pids().isEmpty }, "host + helpers exit")
        }
        #expect(!socketPath.isEmpty)
    }

    // 7
    @Test func aTabPastTheLimitIsRefusedBeforeTheHost() async throws {
        try await withHost { host in
            let client = host.client
            for index in 1...BrowserHostClient.maxTabs {
                try await client.createTab(id: "t\(index)", url: "", width: 320, height: 240)
            }
            let refused = await hostError { try await client.createTab(id: "extra", url: "", width: 320, height: 240) }
            #expect(refused == .tabLimit)
            let stats = try await client.send(BrowserHostRequest(op: "stats"))
            #expect(stats.result?["tabs"] == String(BrowserHostClient.maxTabs))
            #expect(await client.tabs.count == BrowserHostClient.maxTabs)
        }
    }

    // 8 (#323): described focus, click, text calls and a move reach the page; the host reports caret and the hover cursor.
    @Test func describedInputClicksTypesAndReportsTheCaretAndCursor() async throws {
        try await withHost { host in
            try await host.openTestPage("t1")
            let client = host.client
            _ = try await host.evaluate("t1", "document.body.insertAdjacentHTML('beforeend', '<input id=\"f\" style=\"position:absolute;left:0;top:300px;width:200px\">'); 1")
            // Ready = the layer is up: ctx arrived and the page's animation frames advance (input before that is lost).
            _ = try await host.event(BrowserHostEventName.ctx, tab: "t1", after: 0)
            let frames = try #require(try await host.evaluate("t1", "__counter()") as? Int)
            try await host.waitUntil("frames advance") { try await host.evaluate("t1", "__counter()") as? Int ?? 0 > frames + 5 }
            _ = try await client.send(.input(tab: "t1", .focus(true)))
            // Hover over the link (CEF CT_HAND = 2), then over the input (CT_IBEAM = 3); each step waits after its own mark.
            var mark = host.mark
            _ = try await client.send(.input(tab: "t1", .mouse(try .init(phase: .move, x: 30, y: 172))))
            _ = try await host.event(BrowserHostEventName.cursor, tab: "t1", after: mark) { $0.data["type"] == "2" }
            mark = host.mark
            _ = try await client.send(.input(tab: "t1", .mouse(try .init(phase: .move, x: 20, y: 310))))
            _ = try await host.event(BrowserHostEventName.cursor, tab: "t1", after: mark) { $0.data["type"] == "3" }
            _ = try await client.send(.input(tab: "t1", .mouse(try .init(phase: .down, x: 10, y: 10))))
            _ = try await client.send(.input(tab: "t1", .mouse(try .init(phase: .up, x: 10, y: 10))))
            #expect(try await host.evaluate("t1", "__clicks()") as? Int == 1)
            mark = host.mark
            _ = try await client.send(.input(tab: "t1", .mouse(try .init(phase: .down, x: 20, y: 310))))
            _ = try await client.send(.input(tab: "t1", .mouse(try .init(phase: .up, x: 20, y: 310))))
            // The renderer takes focus asynchronously: text sent before the field is the focused input client is lost.
            try await host.waitUntil("input focused") { try await host.evaluate("t1", "document.activeElement.id") as? String == "f" }
            _ = try await client.send(.input(tab: "t1", .text(try .init(calls: #"[{"op":"insert","s":"hi","r":[-1,0]}]"#))))
            let typed = try await host.evaluate("t1", "document.getElementById('f').value") as? String
            #expect(typed == "hi")
            let text = try await host.event(BrowserHostEventName.text, tab: "t1", after: mark) { $0.data["sel"] == "2,0" }
            guard case .caret(let caret)? = BrowserViewerKind(hostEvent: text) else { Issue.record("no caret in \(text)"); return }
            #expect(caret.h > 0)
        }
    }

    // 9 (#343): every helper of this run (any process of the run but the host, not picked by type) runs sandboxed. A
    // secret file outside the allowed paths: the kernel denies the helpers file-read-data while the (unsandboxed) host may
    // read it, so the check itself is meaningful; the renderer may still read its own framework (rendering works: title +
    // evaluate). A renderer and a GPU helper are required (waited for: none = failure); another helper that exits while
    // being checked is skipped. The second row passes sandbox-off switches as extras: the launcher drops them
    // (`sandboxOffSwitches`), so the helpers stay sandboxed (the host's own refusal: #10).
    @Test(arguments: [[], ["--no-sandbox", "-disable-gpu-sandbox", "--renderer-cmd-prefix=/usr/bin/env", "--in-process-gpu"]])
    func allHelpersAreSandboxed(extraArgs: [String]) async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let secret = dir.url.appending(path: "secret.txt")
        try Data("secret".utf8).write(to: secret)
        let framework = Self.builtApp.appending(path: "Contents/Frameworks/Chromium Embedded Framework.framework/Chromium Embedded Framework").path
        try await withHost(extraArgs: extraArgs) { host in
            try await host.openTestPage("t1")
            #expect(try await host.evaluate("t1", "1+1") as? Int == 2)
            let scope = host.scope
            let helpers: @Sendable (String) -> [pid_t] = { type in
                RealBrowserHostTests.processes { scope.contains($0) && $0.contains(" --type=\(type)") }
            }
            _ = await Self.eventually { !helpers("renderer").isEmpty && !helpers("gpu-process").isEmpty }
            let renderers = helpers("renderer")
            let required = Set(renderers + helpers("gpu-process"))
            try #require(!renderers.isEmpty, "no renderer helper of this run")
            try #require(required.count > renderers.count, "no GPU helper of this run")
            let hostPID = try #require(host.hostPID())
            #expect(SandboxCheck.isSandboxed(hostPID) == false, "host \(hostPID)")
            #expect(SandboxCheck.mayRead(hostPID, secret.path) == true, "control: the host reads the secret")
            let others = host.pids().filter { $0 != hostPID }
            #expect(required.isSubset(of: others), "renderer/GPU \(required) outside the run's pids \(others)")
            for pid in others {
                let sandboxed = SandboxCheck.isSandboxed(pid)
                let readsSecret = SandboxCheck.mayRead(pid, secret.path)
                if kill(pid, 0) != 0, errno == ESRCH, !required.contains(pid) { continue }  // exited meanwhile
                #expect(sandboxed == true, "helper \(pid) unsandboxed")
                #expect(readsSecret == false, "helper \(pid) may read \(secret.path)")
            }
            for pid in renderers {
                #expect(SandboxCheck.mayRead(pid, framework) == true, "renderer \(pid) cannot read its framework")
            }
        }
    }

    // 10 (#343): the host itself refuses sandbox-off switches (any spelling) before it binds its socket or starts CEF:
    // exit 64 + a `refusing --<name>` line, no socket file. Launched directly (the launcher would drop the switch).
    @Test(arguments: ["--no-sandbox", "-no-sandbox", "--single-process", "--browser-subprocess-path=/tmp/x"])
    func hostRefusesSandboxOffSwitches(argument: String) throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let run = dir.url.appending(path: "run", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let socket = run.appending(path: "browser-host.sock")
        let process = Process()
        process.executableURL = BrowserHostLocation.executable(in: Self.builtApp)
        process.arguments = ["--socket", socket.path, "--profile", dir.url.appending(path: "profile").path, "--token-fd", "3", argument]
        let stderr = Pipe()
        process.standardError = stderr
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let log = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let name = String(argument.drop { $0 == "-" }.prefix { $0 != "=" })
        #expect(process.terminationStatus == UnixSocketHostLauncher.exitMisconfigured, "exit \(process.terminationStatus): \(log)")
        #expect(log.contains("refusing --\(name)"), "log: \(log)")
        #expect(!FileManager.default.fileExists(atPath: socket.path), "socket bound before the refusal")
    }

    // 11 (#344): native UI through the client: no viewer = policy (no event), viewer = events + answers (context menu,
    // select held (stats select_held, cdp alive) then chosen through its item, file chooser timeout), select hook engaged.
    // Host run with --native-timeout 3.
    @Test func nativeUIGoesToTheViewerAndIsPolicyWithoutOne() async throws {
        try await withHost(extraArgs: ["--native-timeout", "3"]) { host in
            let client = host.client
            let start = host.mark
            try await client.createTab(id: "n1", url: host.url("/native.html"), width: 800, height: 600)
            _ = try await host.event(BrowserHostEventName.title, tab: "n1", after: start) { $0.data["title"] == "Native UI Test" }
            _ = try await host.event(BrowserHostEventName.ctx, tab: "n1", after: start)
            func click(_ x: Double, _ y: Double, _ button: BrowserHostInput.MouseButton = .left) async throws {
                _ = try await client.send(.input(tab: "n1", .mouse(try .init(phase: .down, button: button, x: x, y: y))))
                _ = try await client.send(.input(tab: "n1", .mouse(try .init(phase: .up, button: button, x: x, y: y))))
            }
            var mark = host.mark
            try await click(100, 180, .right)
            try await click(60, 90)
            try await host.waitUntil("file chooser cancelled") { try await host.evaluate("n1", "__files()") as? String == "cancel" }
            #expect(!host.events.dropFirst(mark).contains { [BrowserHostEventName.menu, BrowserHostEventName.file].contains($0.event) })

            try await client.setViewer(tab: "n1", attached: true)
            mark = host.mark
            try await click(100, 180, .right)
            let menuEvent = try await host.event(BrowserHostEventName.menu, tab: "n1", after: mark)
            guard case .menu(let menu)? = BrowserViewerKind(hostEvent: menuEvent) else {
                Issue.record("no menu in \(menuEvent)")
                return
            }
            // CEF Alloy's page menu (measured CEF 156) = Back, Forward (Print, View Source removed by the host; no Reload).
            #expect(menu.kind == .context && menu.items.contains { $0.title == "Back" }, "\(menu)")
            _ = try await client.send(.answer(tab: "n1", id: menu.id, .index(-1)))

            mark = host.mark
            try await click(100, 30)
            let selectEvent = try await host.event(BrowserHostEventName.menu, tab: "n1", after: mark)
            guard case .menu(let select)? = BrowserViewerKind(hostEvent: selectEvent), select.kind == .select,
                  let delta = select.items.firstIndex(where: { $0.title.trimmingCharacters(in: .whitespaces) == "delta" }) else {
                Issue.record("no select menu in \(selectEvent)")
                return
            }
            // Held in the hook's nested run loop: the host keeps answering (bounded exception to never-block).
            let held = try await client.send(BrowserHostRequest(op: "stats"))
            #expect(held.result?["select_held"] == "1")
            #expect(try await host.evaluate("n1", "1+1") as? Int == 2, "renderer and cdp alive while the select is held")
            _ = try await client.send(.answer(tab: "n1", id: select.id, .index(delta)))
            try await host.waitUntil("select chose delta") {
                try await host.evaluate("n1", "__select()") as? String == #"{"value":"delta","changes":1}"#
            }

            mark = host.mark
            try await click(60, 90)
            let fileEvent = try await host.event(BrowserHostEventName.file, tab: "n1", after: mark)
            guard case .fileChooser(let chooser)? = BrowserViewerKind(hostEvent: fileEvent) else {
                Issue.record("no file chooser in \(fileEvent)")
                return
            }
            // `accept=".png,image/jpeg"`: the MIME type expands to every jpeg extension Chromium knows (measured: pjp, jpe,
            // pjpeg, jpg, jfif, jpeg, png).
            #expect(chooser.mode == .open && Set(chooser.extensions).isSuperset(of: ["png", "jpg", "jpeg"]), "\(chooser)")
            let cancelled = try await host.event(BrowserHostEventName.nativeCancelled, tab: "n1", after: mark) {
                $0.data["id"] == String(chooser.id)
            }
            #expect(BrowserViewerKind(hostEvent: cancelled) == .nativeCancelled(chooser.id))
            let stats = try await client.send(BrowserHostRequest(op: "stats"))
            #expect(stats.result?["select_hook"] == "1" && stats.result?["native_pending"] == "0" && stats.result?["select_held"] == "0")
        }
    }

    // 12 (#398): a page's declared icon arrives as `favicon{url,png}` (a PNG the daemon accepts); a page that declares
    // none gets Chromium's /favicon.ico candidate, a 404 here, so `png` is "".
    @Test func aPagesFaviconIsFetchedAndReEncodedAndAMissingOneIsEmpty() async throws {
        try await withHost { host in
            let client = host.client
            var mark = host.mark
            let page = host.url("/favicon.html")
            try await client.createTab(id: "f1", url: page, width: 800, height: 600)
            let found = try await host.event(BrowserHostEventName.favicon, tab: "f1", after: mark) { $0.data["png"]?.isEmpty == false }
            #expect(found.data["url"] == page)
            let png = try #require(Data(base64Encoded: found.data["png"] ?? ""))
            #expect(BrowserFavicon.isValid(png), "\(png.count) bytes")

            mark = host.mark
            let plain = host.url("/index.html")
            try await client.navigate(tab: "f1", url: plain, origin: .person)
            let none = try await host.event(BrowserHostEventName.favicon, tab: "f1", after: mark) { $0.data["url"] == plain }
            #expect(none.data["png"] == "")
        }
    }

    // 13 (#415): the inspector surface opens (its own ctx on `<tab>#inspector`, the frontend attaches over the loopback
    // bridge and is fed), closes on request (no inspector.closed), and a renderer crash ends it with one inspector.closed.
    @Test func inspectorOpensClosesAndEndsWithACrash() async throws {
        try await withHost { host in
            let client = host.client
            try await host.openTestPage("t1")
            let surface = BrowserHostSurface.inspector(of: "t1")
            func stats() async throws -> [String: String] {
                try await client.send(BrowserHostRequest(op: "stats")).result ?? [:]
            }
            var mark = host.mark
            let open = try await client.send(BrowserHostRequest(op: BrowserHostOp.inspectorOpen, tab: "t1"))
            #expect(open.ok && (open.result ?? [:]).isEmpty)
            let ctx = try await host.event(BrowserHostEventName.ctx, tab: surface, after: mark)
            #expect(Int(ctx.data["id"] ?? "") ?? 0 != 0)
            try await host.waitUntil("frontend attached and fed") {
                let s = try await stats()
                return s["inspector_connected"] == "1" && s["inspector_domains"]?.contains("DOM:") == true
            }
            #expect(try await host.evaluate("t1", "1+1") as? Int == 2, "agent cdp keeps working")
            let refused = await hostError { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.zoom, tab: surface, args: ["level": "1"])) }
            #expect(refused == .host(code: "invalidRequest", message: "zoom is not an inspector surface op"))

            mark = host.mark
            let close = try await client.send(BrowserHostRequest(op: BrowserHostOp.inspectorClose, tab: "t1"))
            #expect(close.ok)
            try await host.waitUntil("surface released") {
                let s = try await stats()
                return s["inspectors"] == "0" && s["inspectors_closing"] == "0" && s["inspector_connected"] == "0"
            }
            #expect(!host.events.dropFirst(mark).contains { $0.event == BrowserHostEventName.inspectorClosed })

            _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.inspectorOpen, tab: "t1"))
            try await host.waitUntil("reopened frontend attached") { try await stats()["inspector_connected"] == "1" }
            mark = host.mark
            // Renderers one at a time, newest first, until the page's dies (the frontend may live in a reused spare
            // renderer; drive_host.py goes oldest first, so the two runs cover both orders).
            let renderers = Self.processes { host.scope.contains($0) && $0.contains("(Renderer)") }.sorted(by: >)
            for pid in renderers {
                if host.events.dropFirst(mark).contains(where: { $0.event == BrowserHostEventName.tabCrashed && $0.tab == "t1" }) { break }
                kill(pid, SIGKILL)
                try await Task.sleep(for: .milliseconds(700))
            }
            let closed = try await host.event(BrowserHostEventName.inspectorClosed, tab: surface, after: mark)
            let reason = BrowserHostInspectorClosedReason(rawValue: closed.data["reason"] ?? "")
            #expect(reason != nil, "\(closed.data)")
            // The host emits tab.crashed before closing the inspector for the page's crash: then the reason is `crashed`.
            let all = host.events
            let crashedAt = all.firstIndex { $0.event == BrowserHostEventName.tabCrashed && $0.tab == "t1" }
            let closedAt = all.firstIndex { $0.event == BrowserHostEventName.inspectorClosed && $0.tab == surface }
            if let crashedAt, let closedAt, closedAt > crashedAt { #expect(reason == .crashed) }
            print("MEASURED inspector.closed reason \(reason?.rawValue ?? "?") (page first: \(String(describing: crashedAt.map { $0 < (closedAt ?? 0) })))")
            try await host.waitUntil("crashed inspector released") {
                let s = try await stats()
                return s["inspectors"] == "0" && s["inspectors_closing"] == "0"
            }
            #expect(host.events.dropFirst(mark).filter { $0.event == BrowserHostEventName.inspectorClosed }.count == 1)
        }
    }

    // MARK: Harness

    struct NoEvent: Error, CustomStringConvertible {
        var description: String
    }

    final class Host: Sendable {
        let client: BrowserHostClient
        let socket: URL
        let port: UInt16
        /// Command-line substrings that mark this run's processes (`RealBrowserHostTests.scope`).
        let scope: RealBrowserHostTests.Scope
        private let log = Mutex<[BrowserHostEvent]>([])
        private let collector = Mutex<Task<Void, Never>?>(nil)

        init(client: BrowserHostClient, socket: URL, port: UInt16, scope: RealBrowserHostTests.Scope) {
            self.client = client
            self.socket = socket
            self.port = port
            self.scope = scope
        }

        func start() async {
            let stream = await client.events
            let task = Task {
                for await event in stream { self.log.withLock { $0.append(event) } }
            }
            collector.withLock { $0 = task }
        }

        var events: [BrowserHostEvent] { log.withLock { $0 } }
        var mark: Int { log.withLock { $0.count } }

        func url(_ path: String) -> String { "http://127.0.0.1:\(port)\(path)" }

        /// The first event named `name` (for `tab`) after `mark` that passes `matching` (bounded by the time limit).
        func event(_ name: String, tab: String, after mark: Int,
                   matching: @Sendable (BrowserHostEvent) -> Bool = { _ in true }) async throws -> BrowserHostEvent {
            var found: BrowserHostEvent?
            _ = await RealBrowserHostTests.eventually {
                found = log.withLock { all in
                    all.dropFirst(mark).first { $0.event == name && $0.tab == tab && matching($0) }
                }
                return found != nil
            }
            if let found { return found }
            throw NoEvent(description: "no \(name) event for \(tab); saw \(events.dropFirst(mark).map { "\($0.event) \($0.tab ?? "-") \($0.data)" })")
        }

        /// Polls `condition` until true (bounded by the time limit).
        func waitUntil(_ what: String, _ condition: () async throws -> Bool) async throws {
            guard try await RealBrowserHostTests.eventually(condition) else {
                throw NoEvent(description: "timed out waiting for \(what)")
            }
        }

        /// Creates a person tab on index.html and waits for its title.
        func openTestPage(_ id: String) async throws {
            let mark = mark
            try await client.createTab(id: id, url: url("/index.html"), width: 801, height: 601)
            _ = try await event(BrowserHostEventName.title, tab: id, after: mark) { $0.data["title"] == RealBrowserHostTests.title }
        }

        /// `Runtime.evaluate` over cdp: the result's `value` (makes the tab agent).
        func evaluate(_ tab: String, _ expression: String, userGesture: Bool = false) async throws -> Any? {
            let call: [String: Any] = ["method": "Runtime.evaluate",
                                       "params": ["expression": expression, "userGesture": userGesture, "returnByValue": true]]
            let m = String(decoding: try JSONSerialization.data(withJSONObject: call), as: UTF8.self)
            let reply = try await client.send(BrowserHostRequest(op: BrowserHostOp.cdp, tab: tab, args: ["m": m]))
            let raw = try #require(reply.result?["m"])
            let json = try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
            let outer = try #require(json["result"] as? [String: Any], "cdp error: \(raw)")
            return (outer["result"] as? [String: Any])?["value"]
        }

        /// The host process (its command line carries our unique socket path).
        func hostPID() -> pid_t? {
            let socket = socket.path
            return RealBrowserHostTests.processes { $0.contains(socket) }.first
        }

        /// Every process of this run (host + helpers).
        func pids() -> [pid_t] { RealBrowserHostTests.runPIDs(scope) }

        func stopCollecting() {
            collector.withLock { $0?.cancel() }
        }
    }

    /// Runs `body` against a fresh client on a temp run dir + profile; always stops the client, SIGKILLs leftovers and
    /// expects no host process afterwards. `extraArgs` go to the host (`UnixSocketHostLauncher(extraHostArguments:)`);
    /// `logURL` = where the host log goes (default: inside the run dir, removed on return; the stderr tail lands at exit).
    func withHost(app: URL = RealBrowserHostTests.builtApp, bundledBuild: @escaping @Sendable () -> String? = { nil },
                  extraArgs: [String] = [], logURL: URL? = nil, _ body: (Host) async throws -> Void) async throws {
        try #require(FileManager.default.isExecutableFile(atPath: BrowserHostLocation.executable(in: app).path),
                     "build the host: scripts/browser-host/build.sh")
        // Only this app bundle's processes (a leftover of an earlier run of this worktree); hosts of other runs are fine.
        let appScope = Self.scope(app: app)
        #expect(Self.runPIDs(appScope).isEmpty, "a host of \(app.path) is already running")
        let dir = try TempDir()
        defer { dir.remove() }
        let server = try await LoopbackHTTPServer.start(Self.serve)
        defer { server.stop() }
        let socket = dir.url.appending(path: "run/browser-host.sock")
        let hostLog = logURL ?? dir.url.appending(path: "browser-host.log")
        let launcher = UnixSocketHostLauncher(appURL: app, socketURL: socket,
                                              profileURL: dir.url.appending(path: "profile", directoryHint: .isDirectory),
                                              logURL: hostLog, extraHostArguments: extraArgs)
        let client = BrowserHostClient(launcher: launcher, bundledBuild: bundledBuild, restartDelay: .milliseconds(200))
        let host = Host(client: client, socket: socket, port: server.port, scope: Self.scope(app: app, socket: socket))
        await host.start()
        var thrown: (any Error)?
        do {
            try await body(host)
        } catch {
            thrown = error
        }
        // Detached: a tripped time limit cancels the test task, and the teardown must still run. Kills this run's only.
        let leftovers = await Task.detached { () -> [pid_t] in
            await client.stop()
            _ = await Self.eventually(timeout: TestTiming.prompt) { host.pids().isEmpty }
            let left = host.pids()
            for pid in left { kill(pid, SIGKILL) }
            return left
        }.value
        host.stopCollecting()
        #expect(leftovers.isEmpty, "browser host processes left after stop(): \(leftovers)")
        if ProcessInfo.processInfo.environment["PERCOLATOR_REAL_BROWSER_HOST_LOG"] != nil || !leftovers.isEmpty || thrown != nil,
           let log = try? String(contentsOf: hostLog, encoding: .utf8) {
            print("browser-host.log:\n\(log.suffix(6000))")
        }
        if let thrown { throw thrown }
    }

    /// A 1x1 PNG, served as `/icon.png` (favicon.html's icon, #398).
    static let iconPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    /// Serves `helpers/browser-host/tests/page` (query ignored) and `/icon.png`.
    static func serve(_ request: LoopbackHTTPServer.Request) -> LoopbackHTTPServer.Reply {
        var path = String(request.path.prefix { $0 != "?" })
        if path == "/" { path = "/index.html" }
        if path == "/icon.png" { return .body(iconPNG, status: 200, headers: ["Content-Type": "image/png"]) }
        let file = page.appending(path: String(path.dropFirst()))
        guard !path.contains(".."), let data = try? Data(contentsOf: file) else {
            return .body(Data("not found".utf8), status: 404)
        }
        let type = switch file.pathExtension {
        case "html": "text/html; charset=utf-8"
        case "mp4": "video/mp4"
        case "webm": "video/webm"
        default: "text/plain; charset=utf-8"
        }
        return .body(data, status: 200, headers: ["Content-Type": type])
    }

    // MARK: Helpers

    private func hostError(_ body: () async throws -> Void) async -> BrowserHostError? {
        do {
            try await body()
            return nil
        } catch {
            return error as? BrowserHostError
        }
    }

    /// The global `waitFor` (no deadline; the test's time limit bounds it), which `waitFor(_:_:)` of this type shadows.
    static func eventually(_ condition: () async throws -> Bool) async rethrows -> Bool {
        try await PercolatorCoreTests.waitFor(every: .milliseconds(50), condition)
    }

    /// Whether `condition` holds within `grace`: only for a teardown in a detached task, which the time limit cannot
    /// cancel (a `waitFor` there would hang), followed by a SIGKILL of what is left.
    static func eventually(timeout grace: Duration, _ condition: @escaping @Sendable () async -> Bool) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await PercolatorCoreTests.waitFor(every: .milliseconds(50), condition) }
            group.addTask {
                try? await Task.sleep(for: grace)
                return await condition()
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// Every host and helper process (any browser host on this Mac).
    /// This run's host and helper processes only: argv[0] inside the app under test (raw or resolved path; the helpers
    /// live inside it) or a command line holding the run's unique socket path. Never a host of another run, worktree or
    /// install, nor a shell that merely names the app in its arguments.
    struct Scope: Sendable {
        var apps: [String]
        var sockets: [String]

        func contains(_ command: String) -> Bool {
            apps.contains { command.hasPrefix($0) } || sockets.contains { command.contains($0) }
        }
    }

    static func scope(app: URL, socket: URL? = nil) -> Scope {
        let apps = Set([app.path, app.resolvingSymlinksInPath().path]).map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let sockets = socket.map { Array(Set([$0.path, $0.resolvingSymlinksInPath().path])) } ?? []
        return Scope(apps: apps, sockets: sockets)
    }

    static func runPIDs(_ scope: Scope) -> [pid_t] {
        processes { scope.contains($0) }
    }

    /// Pids (not ours) whose full command line passes `matching` (`ps`, plain string tests: no regex quoting).
    static func processes(_ matching: (String) -> Bool) -> [pid_t] {
        let output = (try? run("/bin/ps", ["-axo", "pid=,command="], allowFailure: true)) ?? ""
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.drop { $0 == " " }
            guard let space = trimmed.firstIndex(of: " "), let pid = pid_t(trimmed[..<space]), pid != getpid(),
                  matching(String(trimmed[space...].drop { $0 == " " })) else { return nil }
            return pid
        }
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String], allowFailure: Bool = false) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if !allowFailure, process.terminationStatus != 0 {
            throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: "\(tool) \(arguments) exited \(process.terminationStatus)"])
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Appends `.1` to the bundle's CFBundleVersion (rewrites `plist`, which must be the test's own file).
    static func bumpBundleVersion(_ plist: URL) throws {
        var info = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        let version = try #require(info["CFBundleVersion"] as? String)
        info["CFBundleVersion"] = version + ".1"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist, options: .atomic)
    }

    static func mode(_ path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & 0o777
    }

    /// All windows the process owns (also off-screen ones).
    static func windowCount(pid: pid_t) -> Int {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter { ($0[kCGWindowOwnerPID as String] as? Int) == Int(pid) }.count
    }

    static func rawConnect(_ path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.prefix(buffer.count - 1).enumerated() { buffer[index] = byte }
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    /// The peer closed `fd` (EOF or reset) within `within`.
    static func closedByPeer(_ fd: Int32, within: Duration) -> Bool {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let milliseconds = Int32(within.components.seconds * 1000)
        guard poll(&descriptor, 1, milliseconds) == 1 else { return false }
        var byte: UInt8 = 0
        return read(fd, &byte, 1) <= 0
    }
}
