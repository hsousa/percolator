import AppKit
import XCTest

/// The website's and App Store's Mac captures (#1185), run by `scripts/capture-marketing.sh` only
/// (`TEST_RUNNER_PERCOLATOR_CAPTURE=1`; skipped in the UI lane). Boots the #1182 demo scene (`percolator-ui-harness demo`,
/// which the Debug app build copies beside the products), opens the app on it in light and dark at a fixed window
/// size, walks every state and attaches each as a PNG named `mac-<state>[-screen]-<appearance>` (kept on success). The
/// script exports and crops them (`website/captures.json`); a state's name is the contract between the two.
@MainActor
final class MarketingCaptureUITests: XCTestCase {
    /// The window's frame in points (bottom-left origin) on the VM's 1440x900 pt screen (`XCSLOT_VM_DISPLAY`): the
    /// site's product window is drawn at 1280x760.
    static let windowFrame = "80 70 1280 760 0 0 1440 900 "

    private final class SceneBox: @unchecked Sendable {
        var harness: Process?
        var root: URL?
        var app: XCUIApplication?
    }

    private let scene = SceneBox()
    private var app: XCUIApplication! { scene.app }

    override func setUp() async throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["PERCOLATOR_CAPTURE"] == "1" else {
            throw XCTSkip("marketing captures run only from scripts/capture-marketing.sh")
        }
        addTeardownBlock { [scene] in
            scene.app?.terminate()
            if let harness = scene.harness, harness.isRunning {
                // SIGTERM tears the scene down (daemon, page server, the simulator it created).
                harness.terminate()
                if !TestDaemon.waitForExit(harness, timeout: 60) { Foundation.kill(harness.processIdentifier, SIGKILL) }
            }
            if let root = scene.root { try? FileManager.default.removeItem(at: root) }
        }
    }

    func testCaptureEveryState() throws {
        // The captures are drawn for a 1440x900 pt retina screen: an xcslot without XCSLOT_VM_DISPLAY (#1185) leaves the
        // image's 1024x768, where the 1280x760 window doesn't fit.
        let screen = try XCTUnwrap(NSBitmapImageRep(data: XCUIScreen.main.screenshot().pngRepresentation))
        guard screen.pixelsWide == 2880, screen.pixelsHigh == 1800 else {
            throw SceneError(message: "screen is \(screen.pixelsWide)x\(screen.pixelsHigh) px, not 2880x1800: run with an xcslot that has XCSLOT_VM_DISPLAY")
        }
        // A fresh scene per appearance: the first pass reads sessions (unread dots), moves tabs and saves window state.
        for appearance in ["light", "dark"] {
            let info = try bootScene()
            launch(home: info.home, appearance: appearance)
            defer {
                app.terminate()
                attachLogs(home: info.home, appearance: appearance)
                stopScene()
            }
            try pairRemotes(info.remotes ?? [])
            try captureStates(appearance: appearance)
        }
    }

    // MARK: Scene

    private struct SceneError: Error, CustomStringConvertible {
        var message: String
        var description: String { message }
    }

    private struct SceneInfo: Decodable {
        struct Session: Decodable {
            var name: String
        }

        struct Remote: Decodable {
            var name: String
            var link: String
        }

        var home: String
        var sessions: [Session]
        /// #1195: the world's remote hosts (a daemon each), paired from their invitations before the captures.
        var remotes: [Remote]?
    }

    private func bootScene() throws -> SceneInfo {
        let daemon = try XCTUnwrap(ProcessInfo.processInfo.environment["PERCOLATORD_BINARY"], "PERCOLATORD_BINARY unset")
        // <products>/Percolator Dev.app/Contents/Helpers/percolatord -> <products>/percolator-ui-harness
        let products = URL(fileURLWithPath: daemon).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let harness = products.appending(path: "percolator-ui-harness")
        guard FileManager.default.isExecutableFile(atPath: harness.path) else {
            throw XCTSkip("no \(harness.path) (a Debug app build copies it there)")
        }
        let root = URL(fileURLWithPath: "/tmp/pcap-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        scene.root = root
        let log = root.appending(path: "harness.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let process = Process()
        process.executableURL = harness
        process.arguments = ["demo", "--daemon", daemon, "--home-root", root.path]
        let output = try FileHandle(forWritingTo: log)
        process.standardOutput = output
        process.standardError = output
        try process.run()
        scene.harness = process
        // The Goose Alarm build and the simulator boot take a few minutes in a VM.
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            if let line = text.split(separator: "\n").first(where: { $0.hasPrefix("{") }) {
                return try JSONDecoder().decode(SceneInfo.self, from: Data(line.utf8))
            }
            guard process.isRunning else { throw SceneError(message: "the demo scene failed:\n\(text)") }
            _ = XCTWaiter().wait(for: [XCTestExpectation(description: "scene poll")], timeout: 1)
        }
        throw SceneError(message: "the demo scene did not come up in 10 min:\n\((try? String(contentsOf: log, encoding: .utf8)) ?? "")")
    }

    private func stopScene() {
        guard let harness = scene.harness else { return }
        if harness.isRunning {
            harness.terminate()
            if !TestDaemon.waitForExit(harness, timeout: 60) { Foundation.kill(harness.processIdentifier, SIGKILL) }
        }
        scene.harness = nil
        if let root = scene.root { try? FileManager.default.removeItem(at: root) }
        scene.root = nil
    }

    /// The harness's and the daemon's logs (their last 256 KB), kept with the captures: the scene runs inside the VM.
    private func attachLogs(home: String, appearance: String) {
        let logs = [scene.root?.appending(path: "harness.log"), URL(fileURLWithPath: home).appending(path: "daemon.log")]
        for case let log? in logs {
            guard let data = try? Data(contentsOf: log) else { continue }
            let attachment = XCTAttachment(data: data.suffix(256 * 1024), uniformTypeIdentifier: "public.plain-text")
            attachment.name = "log-\(appearance)-\(log.lastPathComponent)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func launch(home: String, appearance: String) {
        let app = XCUIApplication()
        app.launchEnvironment["PERCOLATOR_HOME"] = home
        app.launchArguments += ["-UITesting", "-SkipDaemonRegistration", "-ApplePersistenceIgnoreState", "YES"]
        app.launchArguments += ["-NSWindow Frame main-AppWindow-1", Self.windowFrame]
        // Overlay scrollers, as on a trackpad Mac (the VM has a mouse: legacy scrollers always show).
        app.launchArguments += ["-AppleShowScrollBars", "WhenScrolling"]
        // The VM is light; the app's own flag makes it dark (DEBUG, `LaunchOptions.forcesDarkAppearance`).
        if appearance == "dark" { app.launchArguments += ["-PercolatorDarkAppearance"] }
        scene.app = app
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the app did not come to the foreground")
    }

    // MARK: Remote hosts

    /// Pairs each remote as the person would (File > Add Host…, its invitation link, its name), then shows This Mac
    /// again: the host switcher lists them connected.
    private func pairRemotes(_ remotes: [SceneInfo.Remote]) throws {
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 30))
        guard !remotes.isEmpty else { return }
        let local = element("host-button")
        XCTAssertTrue(local.waitForExistence(timeout: 30), "no host button")
        let localName = try XCTUnwrap(local.value as? String, "the host button names no host")
        for remote in remotes {
            app.menuBars.menuBarItems["File"].click()
            let item = app.menuItems["Add Host…"]
            XCTAssertTrue(item.waitForExistence(timeout: 5), "no Add Host… menu item")
            item.click()
            let picker = element("add-host-mode")
            XCTAssertTrue(picker.waitForExistence(timeout: 10), "no Add Host sheet")
            let radio = picker.radioButtons["Invitation link"]
            let segment = radio.exists ? radio : picker.buttons["Invitation link"]
            XCTAssertTrue(segment.waitForExistence(timeout: 5), "no Invitation link segment")
            segment.click()
            let field = element("add-host-link")
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.click()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(remote.link, forType: .string)
            app.typeKey("v", modifierFlags: .command)
            XCTAssertTrue(element("add-host-preview").waitForExistence(timeout: 10), "\(remote.name): no link preview")
            let name = element("add-host-name")
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            name.click()
            app.typeKey("a", modifierFlags: .command)
            name.typeText(remote.name)
            app.buttons["add-host-connect"].click()
            XCTAssertTrue(element("add-host-cancel").waitForNonExistence(timeout: 30), "\(remote.name): the sheet didn't close once paired")
        }
        // The sheet closes once a host is paired and connected, and the window then shows it: back to This Mac.
        local.click()
        XCTAssertTrue(element("host-popover").waitForExistence(timeout: 5), "no host popover")
        let row = element("host-row-\(localName)")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no row for \(localName)")
        row.click()
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", localName), object: local)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 10), .completed, "the window didn't switch back to \(localName)")
        XCTAssertTrue(element("session-row-Raise the Honk Limit to 11").waitForExistence(timeout: 30), "This Mac's sessions didn't come back")
    }

    // MARK: States

    private func captureStates(appearance: String) throws {
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 30))

        // Hero: Raise the Honk Limit to 11 (agent turn, Diff/Simulator side, terminal bottom), the sidebar with every badge.
        select("Raise the Honk Limit to 11")
        XCTAssertTrue(element("composer-toolbar").waitForExistence(timeout: 30))
        parkPointer(window)
        let simulator = tab(prefix: "tab-simulator:")
        XCTAssertTrue(simulator.waitForExistence(timeout: 60), "no Simulator tab")
        simulator.click()
        // The device list arrives after the tab: wait until the tab names the device, not "Unavailable Simulator".
        let device = element("simulator-device-button")
        let named = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND NOT (label CONTAINS 'Unavailable')"), object: device
        )
        XCTAssertEqual(XCTWaiter().wait(for: [named], timeout: 90), .completed, "the Simulator tab never named its device")
        settle(4)
        capture(window, "hero", appearance, screen: true)

        // New Session (#1231 story, chapter 1): ⌘N's palette page over the same hero window, a prompt typed, not sent.
        // The palette is a child panel over the window: the window shot includes it (a screen crop of its frame).
        app.typeKey("n", modifierFlags: .command)
        let composer = element("palette-new-session").descendants(matching: .any).matching(identifier: "composer-field").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "New Session didn't open in the palette")
        // Pasted, not typed: 57 key events time out on a loaded VM (#1584).
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("Let the snooze button pick a different honk every morning", forType: .string)
        app.typeKey("v", modifierFlags: .command)
        parkPointer(window)
        settle(2)
        capture(window, "palette", appearance)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("palette-new-session").waitForNonExistence(timeout: 5), "Esc didn't close the palette")

        // Diff: the same session, its Diff tab (code + the goose before and after).
        let diff = tab(prefix: "tab-diff")
        XCTAssertTrue(diff.waitForExistence(timeout: 10), "no Diff tab")
        diff.click()
        XCTAssertTrue(element("diff-cards").waitForExistence(timeout: 30), "the Diff tab never showed the diff")
        parkPointer(window)
        settle(2)
        capture(window, "diff", appearance, screen: true)

        // Build queue: the sidebar footer card's popover, cut out by its own frame as the host switcher's below.
        let queue = element("footer-queue")
        XCTAssertTrue(queue.waitForExistence(timeout: 10), "no build queue card")
        queue.click()
        XCTAssertTrue(element("build-queue-popover").waitForExistence(timeout: 10), "the card didn't open the queue")
        let queuePopover = app.popovers.firstMatch
        XCTAssertTrue(queuePopover.waitForExistence(timeout: 5), "the queue popover has no popover element")
        parkPointer(window)
        settle(1)
        capture(window, "queue", appearance, screen: true, windowToo: false)
        attachFrame(queuePopover.frame, anchorY: queue.frame.midY, name: "mac-queue-popover-\(appearance)")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("build-queue-popover").waitForNonExistence(timeout: 5), "Esc didn't close the queue")

        // Browser: Plant Therapist's page in its session's browser tab.
        select("Persist Fern Feelings")
        parkPointer(window)
        let browser = tab(prefix: "tab-browser:")
        XCTAssertTrue(browser.waitForExistence(timeout: 20), "no browser tab")
        browser.click()
        XCTAssertTrue(element("browser-host-loading").waitForNonExistence(timeout: 20), "the page never loaded")
        // The page renders in the browser host (its own process): the app's dark flag doesn't reach it, the tab's
        // appearance does (the Plant Therapist page has a dark style).
        if appearance == "dark" { pickBrowserAppearance("Dark") }
        parkPointer(window)
        settle(3)
        capture(window, "browser", appearance, screen: true)

        // Question waiting: Lost Pigeon Delivery Limits.
        select("Lost Pigeon Delivery Limits")
        parkPointer(window)
        settle(2)
        capture(window, "question", appearance)

        // Approval waiting: Shame the Snooze Button (a child of Raise the Honk Limit to 11).
        select("Shame the Snooze Button")
        parkPointer(window)
        settle(2)
        capture(window, "approval", appearance)

        // Host switcher: the popover over the window (captured as the screen: a popover is its own window), plus its
        // frame (#1223: the site crops the popover by its own frame, never a hand-tuned rect).
        let hosts = element("host-button")
        XCTAssertTrue(hosts.waitForExistence(timeout: 10), "no host button")
        hosts.click()
        XCTAssertTrue(element("host-popover").waitForExistence(timeout: 5), "no host popover")
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), "the host popover has no popover element")
        settle(1)
        capture(window, "hosts", appearance, screen: true, windowToo: false)
        attachFrame(popover.frame, name: "mac-hosts-popover-\(appearance)")
        app.typeKey(.escape, modifierFlags: [])
    }

    // MARK: Helpers

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tab(prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    /// ⋯ > Appearance > `title` on the shown browser tab (as `BrowserTabTests`: by id, else by title).
    private func pickBrowserAppearance(_ title: String) {
        element("browser-menu").click()
        let submenuByID = element("browser-menu-appearance")
        let submenu = submenuByID.waitForExistence(timeout: 5) ? submenuByID : app.menuItems["Appearance"]
        XCTAssertTrue(submenu.waitForExistence(timeout: 5), "the ⋯ menu has no Appearance")
        submenu.click()
        let byID = element("browser-menu-appearance-\(title.lowercased())")
        let item = byID.waitForExistence(timeout: 5) ? byID : submenu.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Appearance has no \(title)")
        item.click()
        settle(2)
    }

    /// The pointer over the transcript's empty middle: no row hover, no tooltip in the shot.
    private func parkPointer(_ window: XCUIElement) {
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.75)).hover()
    }

    private func select(_ session: String) {
        let row = element("session-row-\(session)")
        XCTAssertTrue(row.waitForExistence(timeout: 30), "no sidebar row \(session)")
        row.click()
    }

    /// Lets spinners, the simulator stream and fades reach a still frame. A capture has nothing to poll for.
    private func settle(_ seconds: TimeInterval) {
        _ = XCTWaiter().wait(for: [XCTestExpectation(description: "settle")], timeout: seconds)
    }

    /// Attaches the window (`mac-<state>-<appearance>.png`) and, with `screen`, the whole screen
    /// (`mac-<state>-screen-<appearance>.png`, App Store size).
    private func capture(_ window: XCUIElement, _ state: String, _ appearance: String, screen: Bool = false, windowToo: Bool = true) {
        if windowToo { attach(window.screenshot(), name: "mac-\(state)-\(appearance)") }
        if screen { attach(XCUIScreen.main.screenshot(), name: "mac-\(state)-screen-\(appearance)") }
    }

    /// An element's screen frame in points (top-left origin, as the screen capture) as `<name>.json`:
    /// `{"x":…,"y":…,"width":…,"height":…}` (`capture-marketing.sh` reads it for a `popover` crop), plus `anchorY`, the
    /// middle of the row a left arrow points at.
    private func attachFrame(_ frame: CGRect, anchorY: CGFloat? = nil, name: String) {
        let anchor = anchorY.map { ",\"anchorY\":\($0)" } ?? ""
        let json = "{\"x\":\(frame.minX),\"y\":\(frame.minY),\"width\":\(frame.width),\"height\":\(frame.height)\(anchor)}"
        let attachment = XCTAttachment(data: Data(json.utf8), uniformTypeIdentifier: "public.json")
        attachment.name = "\(name).json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attach(_ shot: XCUIScreenshot, name: String) {
        let attachment = XCTAttachment(data: shot.pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "\(name).png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
