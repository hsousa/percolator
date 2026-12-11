import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore
@testable import PercolatorMCPKit

/// Opt-in (#291 acceptance, part of `RealSimulatorTests`): an agent's `percolator-mcp` tools (`MCPServer` +
/// `DaemonSession` on a `.tool` connection) drive a real simulator through a real `Daemon` (production simctl, the built
/// `percolator-sim-worker`) with no client showing the session: open (boot), screenshot, ui tree, tap through Settings,
/// type into its search field, toggle appearance, launch/openURL, close. Own scratch device; every other booted device
/// stays untouched (each call passes `udid`).
extension RealSimulatorTests {
    @Test func agentToolsDriveARealSimulator() async throws {
        let executable = try #require(BundledExecutable.locate("percolator-sim-worker"), "percolator-sim-worker isn't built")
        let udid = try await createDevice()
        var thrown: (any Error)?
        do {
            try await AgentToolsRig.run(executable: executable) { rig in
                try await exerciseTools(udid: udid, rig: rig)
            }
        } catch {
            thrown = error
        }
        let simctl = simctl
        await Task.detached {
            _ = try? await simctl.run(["shutdown", udid])
            _ = try? await simctl.run(["delete", udid])
        }.value
        if let thrown { throw thrown }
    }

    private func exerciseTools(udid: String, rig: AgentToolsRig) async throws {
        let harness = MCPHarness(context: await rig.context())
        defer { Task { await harness.finish() } }
        let target = #""udid": "\#(udid)""#
        var id = 0
        func call(_ name: String, _ arguments: String = "") async -> (text: String, isError: Bool) {
            id += 1
            let joined = arguments.isEmpty ? "{\(target)}" : "{\(target), \(arguments)}"
            let result = await harness.callTool(id: id, name, arguments: joined)
            return (result.text ?? "", result.isError ?? true)
        }

        // List: our device, shut down.
        id += 1
        let listed = await harness.callTool(id: id, "simulator_list")
        #expect(listed.isError == false)
        #expect(listed.text?.split(separator: "\n").contains { $0.hasPrefix(udid) && $0.hasSuffix("Shutdown") } == true, "\(listed.text ?? "")")

        // Open boots it (a cold boot may outlast one call's 45 s wait: call again).
        var opened = await call("simulator_open")
        for _ in 0..<4 where opened.text.contains("still booting") { opened = await call("simulator_open") }
        try #require(!opened.isError && opened.text.hasPrefix("Opened \(udid)"), "open: \(opened.text)")
        #expect(await rig.daemon.simulators.isAttached(udid))

        // Springboard comes up after Booted: wait for a non-empty tree.
        let home = try await tree(until: "home screen", call) { $0.elements.count > 3 }
        #expect(home.elements.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }, "home: \(home.text)")
        #expect(home.width > 0 && home.height > 0)

        // Screenshot: text + a PNG image part.
        id += 1
        let shot = try #require(await harness.callToolResult(id: id, "simulator_screenshot", arguments: "{\(target)}"))
        let content = try #require(shot["content"]?.arrayValue)
        #expect(shot["isError"]?.boolValue == false, "\(shot)")
        #expect(content.first?["text"]?.stringValue?.hasPrefix("Screenshot of \(udid) ") == true, "\(content.first ?? .null)")
        #expect(content.count == 2)
        #expect(content.last?["type"]?.stringValue == "image")
        #expect(content.last?["mimeType"]?.stringValue == "image/png")
        let png = try #require(content.last?["data"]?.stringValue.flatMap { Data(base64Encoded: $0) })
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), "\(png.count) bytes")

        // Settings: launch, wait for its General row, tap it, the tree changes to General (About row).
        let launched = await call("simulator_app", #""action": "launch", "value": "com.apple.Preferences""#)
        #expect(!launched.isError, "launch: \(launched.text)")
        let settings = try await tree(until: "Settings General row", call) { $0.element(labelled: "General") != nil }
        let general = try #require(settings.element(labelled: "General"))
        // #1368: the worker reads accessibilityIdentifier (Settings names its rows).
        #expect(settings.elements.contains { $0.id != nil }, "no ids in Settings: \(settings.text)")
        let tapped = await call("simulator_tap", #""x": \#(general.x), "y": \#(general.y)"#)
        #expect(!tapped.isError, "tap: \(tapped.text)")
        let generalScreen = try await tree(until: "General screen", call) { $0.element(labelled: "About") != nil }
        #expect(generalScreen.text != settings.text)

        // Typing: back to the Settings root, tap its search field, type, the field's value shows the text.
        _ = await call("simulator_app", #""action": "terminate", "value": "com.apple.Preferences""#)
        _ = await call("simulator_app", #""action": "launch", "value": "com.apple.Preferences""#)
        let root = try await tree(until: "Settings root", call) { $0.searchField != nil && $0.element(labelled: "General") != nil }
        let field = try #require(root.searchField)
        _ = await call("simulator_tap", #""x": \#(field.x), "y": \#(field.y)"#)
        try await Task.sleep(for: .seconds(1))
        let typed = await call("simulator_type", #""text": "Wallpaper""#)
        if typed.isError, typed.text.contains("isn't available") {
            Issue.record("keyboard not available: \(typed.text)")
        } else {
            #expect(!typed.isError, "type: \(typed.text)")
            _ = try await tree(until: "typed search text", call) { $0.text.contains("value=\"Wallpaper\"") }
        }

        // Settings: appearance dark then light, read back by simctl.
        for appearance in ["dark", "light"] {
            let set = await call("simulator_settings", #""setting": "appearance", "value": "\#(appearance)""#)
            #expect(!set.isError, "appearance \(appearance): \(set.text)")
            #expect(Self.text(try await simctl.run(["ui", udid, "appearance"])) == appearance)
        }

        // openURL: a settings deep link, the app comes back (no network needed).
        _ = await call("simulator_button", #""button": "home""#)
        let url = await call("simulator_app", #""action": "openURL", "value": "App-prefs:General""#)
        #expect(!url.isError, "openURL: \(url.text)")

        // #1368: one simulator_run call opens Settings' General screen by label and checks it.
        _ = await call("simulator_app", #""action": "terminate", "value": "com.apple.Preferences""#)
        _ = await call("simulator_app", #""action": "launch", "value": "com.apple.Preferences""#)
        let ran = await call("simulator_run", #"""
            "steps": [{"action": "wait", "label": "General", "role": "Button", "timeout": 20},
                      {"action": "tap", "label": "General", "role": "Button"},
                      {"action": "wait", "label": "About", "timeout": 10}, {"action": "assert", "label": "About"}]
            """#)
        #expect(!ran.isError && ran.text.hasPrefix("Ran 4 steps on \(udid)."), "run: \(ran.text)")

        // Close: shut down, detached.
        let closed = await call("simulator_close")
        // #1350: the answer also names the tab it closed.
        #expect(!closed.isError && closed.text.hasPrefix("Shut down \(udid)."), "close: \(closed.text)")
        #expect(await !rig.daemon.simulators.isAttached(udid))
    }

    /// #1255: on an iPhone Duo, in every pose the agent's screenshot, ui tree, taps and swipes share the displayed screen:
    /// closed (cover), closed and turned 90° with Settings staying portrait (the screen shows it sideways), open (inner,
    /// where the app's frames are landscape on a portrait panel). In each: the screenshot's shape is the tree's, a tap
    /// at the tree's General opens General, and a swipe against the list's direction scrolls it.
    @Test func agentToolsShareOneSpaceOnAFoldedDuo() async throws {
        let executable = try #require(BundledExecutable.locate("percolator-sim-worker"), "percolator-sim-worker isn't built")
        let udid = try await createDevice(type: "iPhone Duo")
        var thrown: (any Error)?
        do {
            try await AgentToolsRig.run(executable: executable) { rig in
                try await exerciseFoldPoses(udid: udid, rig: rig)
            }
        } catch {
            thrown = error
        }
        let simctl = simctl
        await Task.detached {
            _ = try? await simctl.run(["shutdown", udid])
            _ = try? await simctl.run(["delete", udid])
        }.value
        if let thrown { throw thrown }
    }

    private func exerciseFoldPoses(udid: String, rig: AgentToolsRig) async throws {
        let harness = MCPHarness(context: await rig.context())
        defer { Task { await harness.finish() } }
        let target = #""udid": "\#(udid)""#
        var id = 0
        func call(_ name: String, _ arguments: String = "") async -> (text: String, isError: Bool) {
            id += 1
            let joined = arguments.isEmpty ? "{\(target)}" : "{\(target), \(arguments)}"
            let result = await harness.callTool(id: id, name, arguments: joined)
            return (result.text ?? "", result.isError ?? true)
        }
        func screenshotSize() async throws -> (width: Int, height: Int) {
            id += 1
            let shot = try #require(await harness.callToolResult(id: id, "simulator_screenshot", arguments: "{\(target)}"))
            let text = try #require(shot["content"]?.arrayValue?.first?["text"]?.stringValue)
            let size = try #require(text.firstMatch(of: /(\d+)x(\d+) pixels/), "screenshot: \(text)")
            return (try #require(Int(size.1)), try #require(Int(size.2)))
        }

        var opened = await call("simulator_open")
        for _ in 0..<4 where opened.text.contains("still booting") { opened = await call("simulator_open") }
        try #require(!opened.isError && opened.text.hasPrefix("Opened \(udid)"), "open: \(opened.text)")
        _ = try await tree(until: "home screen", call) { $0.elements.count > 3 }

        /// Settings' General screen in the current pose, reached by tapping the tree's General; checks the screenshot's
        /// shape, then scrolls the list with a swipe along its own direction.
        func checkPose(_ pose: String) async throws {
            _ = await call("simulator_app", #""action": "terminate", "value": "com.apple.Preferences""#)
            let launched = await call("simulator_app", #""action": "launch", "value": "com.apple.Preferences""#)
            #expect(!launched.isError, "\(pose) launch: \(launched.text)")
            let settings = try await tree(until: "\(pose): Settings General row", call) { $0.element(labelled: "General") != nil }
            let shot = try await screenshotSize()
            let treeRatio = Double(settings.width) / Double(settings.height), shotRatio = Double(shot.width) / Double(shot.height)
            #expect(abs(treeRatio - shotRatio) < 0.05, "\(pose): screenshot \(shot) vs tree \(settings.width)x\(settings.height)")
            let general = try #require(settings.element(labelled: "General"))
            let tapped = await call("simulator_tap", #""x": \#(general.x), "y": \#(general.y)"#)
            #expect(!tapped.isError, "\(pose) tap: \(tapped.text)")
            let screen = try await tree(until: "\(pose): General screen", call) { $0.element(labelled: "About") != nil && $0.rowAfterAbout != nil }
            let about = try #require(screen.element(labelled: "About")), next = try #require(screen.rowAfterAbout)
            // The list's down direction on the displayed screen (sideways when the screen shows the app turned).
            let length = ((next.x - about.x) * (next.x - about.x) + (next.y - about.y) * (next.y - about.y)).squareRoot()
            try #require(length > 0.01, "\(pose): About and the next row overlap")
            let down = (x: (next.x - about.x) / length, y: (next.y - about.y) / length)
            let from = (x: 0.5 + 0.3 * down.x, y: 0.5 + 0.3 * down.y), to = (x: 0.5 - 0.3 * down.x, y: 0.5 - 0.3 * down.y)
            let swiped = await call("simulator_swipe", #""x1": \#(from.x), "y1": \#(from.y), "x2": \#(to.x), "y2": \#(to.y), "durationMs": 500"#)
            #expect(!swiped.isError, "\(pose) swipe: \(swiped.text)")
            func along(_ element: LiveTree.Element) -> Double { element.x * down.x + element.y * down.y }
            let before = along(about)
            _ = try await tree(until: "\(pose): the General list scrolled", call) { tree in
                // About moved up the list, or scrolled off the screen (a different tree).
                tree.element(labelled: "About").map { along($0) < before - 0.05 } ?? (tree.text != screen.text)
            }
        }

        let closed = await call("simulator_fold", #""pose": "closed""#)
        try #require(!closed.isError, "fold closed: \(closed.text)")
        try await checkPose("closed")

        // Turned with `simulator_rotate` (#1286), folded and open: Settings stays portrait, shown sideways; then back.
        let turned = await call("simulator_rotate", #""orientation": "landscapeRight""#)
        #expect(turned.text.contains("to landscapeRight"), "rotate closed: \(turned.text)")
        try await checkPose("closed, landscapeRight")
        let upright = await call("simulator_rotate", #""orientation": "portrait""#)
        #expect(upright.text.contains("to portrait"), "rotate back closed: \(upright.text)")

        let open = await call("simulator_fold", #""pose": "open""#)
        try #require(!open.isError, "fold open: \(open.text)")
        try await checkPose("open")
        let left = await call("simulator_rotate", #""direction": "left""#)
        #expect(left.text.contains("to landscapeLeft"), "rotate open: \(left.text)")
        try await checkPose("open, landscapeLeft")
        let back = await call("simulator_rotate", #""orientation": "portrait""#)
        #expect(back.text.contains("to portrait"), "rotate back open: \(back.text)")
    }

    /// Polls `simulator_ui_tree` (until the suite's time limit) until `done` holds on two identical reads 1 s apart (a
    /// fresh device's Settings inserts rows while it loads: a tap on a moving row lands elsewhere); throws with the last
    /// tree otherwise.
    private func tree(until what: String, _ call: (String, String) async -> (text: String, isError: Bool),
                      _ done: (LiveTree) -> Bool) async throws -> LiveTree {
        var last = ""
        var found: LiveTree?
        _ = await waitFor {
            let result = await call("simulator_ui_tree", "")
            defer { last = result.text }
            // Right after boot the home screen isn't frontmost for ~15 s: the tool's advice, not a raw worker message.
            if result.isError { #expect(result.text.hasPrefix("No app is in front on"), "ui tree: \(result.text)") }
            if !result.isError, result.text == last, let tree = LiveTree(result.text), done(tree) {
                found = tree
                return true
            }
            // The stability window between the two reads, not a deadline.
            do { try await Task.sleep(for: .seconds(1)) } catch {}
            return false
        }
        if let found { return found }
        Issue.record("no \(what) in the ui tree; last: \(last)")
        throw LiveToolsFailed()
    }
}

private struct LiveToolsFailed: Error {}

/// `simulator_ui_tree` text, parsed: the header size and each element line's role, label, value and tap point.
private struct LiveTree {
    struct Element { var role: String; var label: String?; var value: String?; var id: String?; var x: Double; var y: Double }
    let text: String
    let width: Int, height: Int
    let elements: [Element]

    init?(_ text: String) {
        guard let header = text.firstMatch(of: /^Screen (\d+)x(\d+) points/), let width = Int(header.1), let height = Int(header.2) else { return nil }
        self.text = text
        self.width = width
        self.height = height
        elements = text.split(separator: "\n").compactMap { line in
            guard let tap = line.firstMatch(of: /tap=\(([0-9.]+),([0-9.]+)\)/), let x = Double(tap.1), let y = Double(tap.2) else { return nil }
            let role = String(line.prefix { $0 != " " })
            let label = line.firstMatch(of: /^\S+ "((?:[^"\\]|\\.)*)"/).map { String($0.1) }
            let value = line.firstMatch(of: /\ value="((?:[^"\\]|\\.)*)"/).map { String($0.1) }
            let id = line.firstMatch(of: /\ id="((?:[^"\\]|\\.)*)"/).map { String($0.1) }
            return Element(role: role, label: label, value: value, id: id, x: x, y: y)
        }
    }

    func element(labelled label: String) -> Element? { elements.first { $0.label == label } }
    /// The first button after General's About row in document order (the next row of its list).
    var rowAfterAbout: Element? {
        guard let index = elements.firstIndex(where: { $0.label == "About" }) else { return nil }
        return elements[(index + 1)...].first { $0.role == "Button" && $0.label != nil }
    }
    /// iOS 27 Settings: a floating `TextField value="Search"` at the bottom (a `Button "Search"` row is the Search pane).
    var searchField: Element? { elements.first { ($0.role == "TextField" || $0.role == "SearchField") && $0.value == "Search" } }
}

/// A real `Daemon` (production simctl, the built worker) with a project whose home session the tool connection is scoped to.
private struct AgentToolsRig {
    let daemon: Daemon
    let session: SessionID
    let agent: AgentID
    let socket: URL

    private struct SetupFailed: Error {}

    func context() async -> DaemonSession {
        let token = await daemon.toolTokens.mint(scope: ToolScope(sessionID: session, agentID: agent))
        let socket = socket
        return DaemonSession(sessionID: session) {
            try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
        }
    }

    static func run(executable: URL, _ body: (AgentToolsRig) async throws -> Void) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "live")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            simWorkerFactory: { SimWorkerClient(executable: executable, udid: $0) }, simulatorStatePollInterval: .seconds(3600)
        )
        try await daemon.start()
        do {
            let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
            guard let home = try await client.addProjectWithRootSession(path: repo.path)?.session,
                  let agent = await daemon.manager.store.session(home)?.agents.first?.id else {
                await client.close()
                throw SetupFailed()
            }
            // No client shows the session from here on: the "pane closed" case.
            await client.close()
            try await body(AgentToolsRig(daemon: daemon, session: home, agent: agent, socket: paths.socket))
        } catch {
            await daemon.stop()
            throw error
        }
        await daemon.stop()
    }
}
