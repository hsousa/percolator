import AppKit
import XCTest

/// Base class (main actor: it drives the app's UI): a fresh daemon in a throwaway home per test, and an app launched against it.
@MainActor
class PercolatorUITestCase: XCTestCase {
    /// Holds the launched app for the teardown block (which can't capture the test case: it isn't Sendable).
    private final class AppBox: @unchecked Sendable {
        var app: XCUIApplication?
    }

    private let launched = AppBox()
    var daemon: TestDaemon!
    var app: XCUIApplication! {
        get { launched.app }
        set { launched.app = newValue }
    }

    /// The app's own daemon (This Mac); a suite overrides it to turn remote access on.
    func makeDaemon() throws -> TestDaemon { try TestDaemon() }

    /// A suite whose every test needs the embedded browser host overrides this (skipped without it, #320).
    var requiresBrowserHost: Bool { false }

    /// Skips the test without the embedded browser host (`Contents/Helpers/Percolator Browser Host.app` next to the
    /// daemon binary, absent when CEF couldn't be fetched).
    func requireEmbeddedBrowserHost() throws {
        let binary = ProcessInfo.processInfo.environment["PERCOLATORD_BINARY"] ?? ""
        let hostApp = URL(fileURLWithPath: binary).deletingLastPathComponent().appending(path: "Percolator Browser Host.app")
        guard FileManager.default.fileExists(atPath: hostApp.path) else {
            throw XCTSkip("no embedded browser host at \(hostApp.path) (CEF not fetched)")
        }
    }

    override func setUp() async throws {
        continueAfterFailure = false
        if requiresBrowserHost { try requireEmbeddedBrowserHost() }
        let daemon = try makeDaemon()
        self.daemon = daemon
        // Registered before `start`, so a daemon that starts and then fails to answer is still stopped and removed.
        addTeardownBlock { [launched] in
            launched.app?.terminate()
            daemon.stop()
        }
        try await daemon.start()
    }

    /// A second daemon, standing in for another Mac: remote access on (a loopback port it picks) and its own host id, so
    /// the app (launched against `daemon`) can add it as a remote host at `remoteURL`. Stopped and removed at teardown.
    func startRemoteDaemon(hostID: String = "uitest-remote") async throws -> TestDaemon {
        let remote = try TestDaemon(remote: .on, hostID: hostID)
        addTeardownBlock { remote.stop() }
        try await remote.start()
        try await remote.waitUntilListening()
        return remote
    }

    /// Whether the app restores its windows at launch. Off by default: macOS keeps the last run's window state per
    /// bundle ID outside the throwaway home, and after a crashed run it asks "reopen windows?" in an alert that blocks
    /// the window, so a test would depend on the previous one. A suite testing restore turns it on.
    var restoresWindows: Bool { false }

    /// The main window's frame at every launch, in AppKit's saved-frame form (frame, then the screen it was saved on);
    /// AppKit fits it to a smaller screen (the VM's 1024x768). The scene's default size.
    static let mainWindowFrame = "40 40 1100 720 0 0 1440 900 "

    func launchApp(extraArguments: [String] = [], windowFrame: String? = nil) {
        app = XCUIApplication()
        app.launchEnvironment["PERCOLATOR_HOME"] = daemon.home.path
        app.launchArguments += ["-UITesting", "-SkipDaemonRegistration"] + extraArguments
        // AppKit saves the main window's frame per bundle ID (`NSWindow Frame main-AppWindow-1`), outside the throwaway
        // home and untouched by `-ApplePersistenceIgnoreState`: a test that resizes the window (`SettingsWindowUITests`)
        // left every later one a narrow window (#782). As an argument it overrides the saved frame and is never saved.
        app.launchArguments += ["-NSWindow Frame main-AppWindow-1", windowFrame ?? Self.mainWindowFrame]
        if !restoresWindows { app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"] }
        app.launch()
        // On the host's own screen another app (the terminal running the tests) can keep focus, leaving the window
        // behind everything and disabled; bring the app forward so clicks and keys reach it.
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the app did not come to the foreground")
    }

    /// Any element with this accessibility identifier.
    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Session ▸ New Terminal (no shortcut: ⌘T is Open…, #1535).
    func newTerminal() {
        app.menuBars.menuBarItems["Session"].click()
        let item = app.menuBars.menuItems["New Terminal"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no New Terminal in the Session menu")
        item.click()
    }

    /// Opens the toolbar's + (#1428): the palette in its Open… scope.
    func openAddPalette(file: StaticString = #filePath, line: UInt = #line) {
        let add = element("toolbar-add")
        XCTAssertTrue(add.waitForExistence(timeout: 10), "no + in the toolbar", file: file, line: line)
        add.click()
        XCTAssertTrue(element("palette-destination").waitForExistence(timeout: 5), "+ didn't open Open…", file: file, line: line)
    }

    /// The + palette's row for a built-in tab (`terminal`, `diff`, `files`, `browser`, `simulator`, `tasks`).
    /// Any host: a remote window's rows carry its host (`palette-row-open:<host>:kind:<kind>`).
    func addRow(_ kind: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'palette-row-open:' AND identifier ENDSWITH %@", ":kind:\(kind)")).firstMatch
    }

    /// Opens a built-in tab through the toolbar's + in its usual place.
    func addTab(_ kind: String, file: StaticString = #filePath, line: UInt = #line) {
        openAddPalette(file: file, line: line)
        let row = addRow(kind)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "+ offers no \(kind)", file: file, line: line)
        row.click()
        waitUntilGone("palette-field")
    }

    /// A menu item of an open native menu by its identifier (the settings menu, #1072).
    func menuEntry(_ identifier: String) -> XCUIElement {
        app.menuItems.matching(identifier: identifier).firstMatch
    }

    /// Opens the settings chip's menu (`chip`, default the window's) and then its `submenu`.
    @discardableResult
    func openChipMenu(
        submenu: String, chip: XCUIElement? = nil, file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIElement {
        let chip = chip ?? element("composer-settings")
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "no settings chip", file: file, line: line)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: chip)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "the settings chip stayed disabled", file: file, line: line)
        chip.click()
        let entry = menuEntry(submenu)
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "the settings menu has no \(submenu)", file: file, line: line)
        entry.click()
        return entry
    }

    /// Closes the settings menu showing `submenu`: Escape closes one level or the whole menu, so it is sent only while
    /// the menu is still there (a spare one would close what is behind it, e.g. the palette).
    func closeChipMenu(showing submenu: String, file: StaticString = #filePath, line: UInt = #line) {
        let entry = menuEntry(submenu)
        for _ in 0..<2 where entry.exists {
            app.typeKey(.escape, modifierFlags: [])
            _ = entry.waitForNonExistence(timeout: 2)
        }
        XCTAssertFalse(entry.exists, "the settings menu stayed open", file: file, line: line)
    }

    /// Picks `item` (an identifier) in the settings menu's `submenu`.
    func pickSetting(_ submenu: String, _ item: String, chip: XCUIElement? = nil, file: StaticString = #filePath, line: UInt = #line) {
        openChipMenu(submenu: submenu, chip: chip, file: file, line: line)
        let entry = menuEntry(item)
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "\(item) is missing", file: file, line: line)
        entry.click()
    }

    /// Picks the account titled `title` in New Session's provider row.
    func pickAccount(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        openChipMenu(submenu: "palette-new-session-account", file: file, line: line)
        let entry = menuEntry("palette-new-session-account").menuItems.matching(NSPredicate(format: "title == %@", title)).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "the provider row has no \(title)", file: file, line: line)
        entry.click()
    }

    /// Waits until the settings chip's value (every setting: "Model Opus, Effort High, …") contains `text`.
    func expectSettings(
        _ text: String, chip: XCUIElement? = nil, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line
    ) {
        let chip = chip ?? element("composer-settings")
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: chip)
        XCTAssertEqual(
            XCTWaiter().wait(for: [shown], timeout: timeout), .completed,
            "the settings never showed \(text): \(chip.exists ? String(describing: chip.value) : "no chip")", file: file, line: line)
    }

    /// Waits until no element has this accessibility identifier.
    func waitUntilGone(_ identifier: String, timeout: TimeInterval = 10) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element(identifier))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: timeout), .completed, "\(identifier) is still there")
    }

    /// Hands `url` to the running app as Launch Services does (not `app.open(_:)`: it launches a second
    /// instance, an empty window that is never active, while the URL goes to the first; #185).
    func openLink(_ url: URL) async throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.butitworks.percolator.debug")
        let bundleURL = try XCTUnwrap(running.first?.bundleURL, "the app isn't running")
        XCTAssertEqual(running.count, 1, "one instance of the app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await NSWorkspace.shared.open([url], withApplicationAt: bundleURL, configuration: configuration)
    }

    /// Waits until the window's title is `title` followed by the subtitle: the detail's navigation title leads the
    /// window title ("feature – demo · branch"), so a longer name ("feature2") doesn't match.
    func waitForWindowTitle(_ title: String, timeout: TimeInterval = 10) {
        let window = app.windows.firstMatch
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title BEGINSWITH %@", title + " – "), object: window)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed, "window title is \"\(window.title)\", not \"\(title) – …\"")
    }

    /// The project's header in the sidebar: selecting it shows the project page (#892).
    func projectHeader(_ project: String = "demo") -> XCUIElement {
        element("project-header-\(project)")
    }

    /// The seeded root session's row (`TestDaemon.seed` names it after the project).
    func rootRow(_ project: String = "demo") -> XCUIElement {
        element("session-row-\(project)")
    }

    /// The project header's `+` (`new-session-<project>`), which shows only while the header is hovered or selected:
    /// hovers the header first (moving the pointer onto the `+` to click it keeps the header hovered).
    func newSessionButton(_ project: String = "demo", timeout: TimeInterval = 20) -> XCUIElement {
        let header = projectHeader(project)
        XCTAssertTrue(header.waitForExistence(timeout: timeout), "no header for project \(project)")
        header.hover()
        let plus = element("new-session-\(project)")
        if plus.waitForExistence(timeout: 5) { return plus }
        // Hover didn't take (pointer events can be lost): the `+` also shows while the header is selected.
        header.click()
        XCTAssertTrue(plus.waitForExistence(timeout: 5), "no + on the hovered or selected header of \(project)")
        return plus
    }

    /// New Session's palette page (#866; `palette-new-session`).
    func newSessionPage() -> XCUIElement { element("palette-new-session") }

    /// New Session's composer field: the one inside the palette (the window's agent composer has the same id).
    func newSessionField() -> XCUIElement {
        newSessionPage().descendants(matching: .any).matching(identifier: "composer-field").firstMatch
    }

    /// Opens New Session with `open` (⌘N when nil) and waits for its composer.
    func openNewSession(_ open: (() -> Void)? = nil, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        if let open { open() } else { app.typeKey("n", modifierFlags: .command) }
        XCTAssertTrue(newSessionField().waitForExistence(timeout: timeout), "New Session didn't open in the palette", file: file, line: line)
    }

    /// Types `prompt` into New Session's composer and creates with ↵: the palette closes once the session is made.
    func createSession(prompt: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        let field = newSessionField()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "New Session isn't open", file: file, line: line)
        field.click()
        field.typeText(prompt)
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-new-session", timeout: timeout)
    }

    /// The host rows the host button's popover lists (`host-row-<name>` → whether it is the window's host, value
    /// `selected`), opening it and closing it again (Escape).
    func hostPopoverRows(timeout: TimeInterval = 10) -> [String: Bool] {
        let button = element("host-button")
        XCTAssertTrue(button.waitForExistence(timeout: timeout), "no host button")
        button.click()
        let popover = element("host-popover")
        XCTAssertTrue(popover.waitForExistence(timeout: 5), "the host button opened no popover")
        let rows = popover.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'host-row-'"))
        var listed: [String: Bool] = [:]
        for row in rows.allElementsBoundByIndex {
            listed[String(row.identifier.dropFirst("host-row-".count))] = (row.value as? String) == "selected"
        }
        XCTAssertTrue(element("host-add").exists, "the popover has no Add Host…")
        XCTAssertTrue(element("host-manage").exists, "the popover has no Manage Hosts…")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5), "the host popover didn't close")
        return listed
    }

    /// One host: the sidebar's host button is there and its popover lists only This Mac, checked.
    func assertOnlyThisMacInHostPopover(_ message: String = "", timeout: TimeInterval = 10) {
        XCTAssertEqual(hostPopoverRows(timeout: timeout), ["This Mac": true], message)
    }

    /// The remote hosts the app has saved (`<PERCOLATOR_HOME>/hosts.json` under `-UITesting`), by name. Readable while a
    /// sheet blocks the window (the footer's popover isn't).
    func savedRemoteHostNames() -> [String] {
        let url = daemon.home.appending(path: "hosts.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hosts = root["hosts"] as? [[String: Any]] else { return [] }
        return hosts.compactMap { $0["name"] as? String }
    }

    /// Waits until the app has `count` remote hosts saved (This Mac never is).
    func waitForSavedRemoteHosts(_ count: Int, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while savedRemoteHostNames().count != count {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return true
    }

    /// Whether the footer's popover, within `timeout`, lists only This Mac (a removed host may take a moment to go).
    func hostPopoverListsOnlyThisMac(timeout: TimeInterval = 10) -> Bool {
        waitForSavedRemoteHosts(0, timeout: timeout) && hostPopoverRows().keys.sorted() == ["This Mac"]
    }

    /// Types `text` into the shown session's composer and sends it.
    func sendPrompt(_ text: String) {
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no composer")
        field.click()
        field.typeText(text)
        element("composer-send").click()
    }

    /// Selects the seeded root session by clicking its row, once the row exists.
    func selectRoot(_ project: String = "demo", timeout: TimeInterval = 20) {
        let row = rootRow(project)
        XCTAssertTrue(row.waitForExistence(timeout: timeout), "no root session row for project \(project)")
        row.click()
    }

    /// Selects the project's header: its page (#892), on Overview unless the window last left it on Settings.
    func openProjectPage(_ project: String = "demo", timeout: TimeInterval = 20) {
        let header = projectHeader(project)
        XCTAssertTrue(header.waitForExistence(timeout: timeout), "no header for project \(project)")
        header.click()
        XCTAssertTrue(
            element("project-page").waitForExistence(timeout: 10) || element("settings-surface").exists, "the project page didn't open"
        )
    }

    /// Selects the seeded root session and then its agent's tab, for tests that talk to its agent.
    func selectRootAgent(_ project: String = "demo", timeout: TimeInterval = 20) {
        selectRoot(project, timeout: timeout)
        waitForRootTitle(project)
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-agent:'")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the root session has no agent tab")
        if !tab.isSelected { tab.click() }
    }

    /// Opens the project's settings the way a person does (#892): select the project header, then Settings on its page.
    /// The page's segments expose no ids (macOS 27): Settings is taken by title under `project-page-tabs`.
    func openProjectSettings(_ project: String = "demo", timeout: TimeInterval = 20) {
        openProjectPage(project, timeout: timeout)
        if !element("settings-surface").exists {
            let tabs = element("project-page-tabs")
            XCTAssertTrue(tabs.waitForExistence(timeout: 10), "the project page has no Overview / Settings switch")
            var segment = tabs.radioButtons["Settings"]
            if !segment.exists { segment = tabs.buttons["Settings"] }
            segment.click()
        }
        XCTAssertTrue(element("settings-surface").waitForExistence(timeout: 10), "the project's settings didn't open")
    }

    /// Waits until the window shows the seeded root session: its title is "<session> – <project>", both the project's name.
    func waitForRootTitle(_ project: String = "demo", timeout: TimeInterval = 10) {
        let window = app.windows.firstMatch
        let title = "\(project) – \(project)"
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title BEGINSWITH %@", title), object: window)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed, "window title is \"\(window.title)\", not \"\(title)\"")
    }

    /// A toggle's state (a switch's value is "1"/"0", a String or an NSNumber depending on the control).
    func isOn(_ identifier: String) -> Bool { Self.isOn(element(identifier)) }

    static func isOn(_ element: XCUIElement) -> Bool {
        switch element.value {
        case let string as String: string == "1"
        case let number as NSNumber: number.intValue == 1
        default: false
        }
    }

    /// Waits until the toggle `identifier` is `on`.
    func waitForOn(_ identifier: String, _ on: Bool, timeout: TimeInterval = 10) {
        let target = element(identifier)
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in Self.isOn(target) == on }, object: nil
        )
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed, "\(identifier) is not \(on ? "on" : "off")")
    }

    /// Opens the build queue popover from the footer's compact card (#1378) and returns the card.
    @discardableResult func openBuildQueue(timeout: TimeInterval = 30) -> XCUIElement {
        let card = element("footer-queue")
        XCTAssertTrue(card.waitForExistence(timeout: timeout), "no build queue card")
        card.click()
        XCTAssertTrue(element("build-queue-popover").waitForExistence(timeout: 10), "the card didn't open the queue")
        return card
    }

    /// Clicks `identifier`, scrolling `container` by `deltaY` per step (negative = down, positive = up) until it is
    /// hittable; a no-op scroll when it already is, a loud `isHittable` failure when six steps don't reach it.
    func clickScrolling(_ identifier: String, in container: String, deltaY: CGFloat) {
        let target = element(identifier)
        XCTAssertTrue(target.waitForExistence(timeout: 10), "no \(identifier) in \(container)")
        let scroller = element(container)
        for _ in 0..<6 where !target.isHittable { scroller.scroll(byDeltaX: 0, deltaY: deltaY) }
        XCTAssertTrue(target.isHittable, "\(identifier) isn't hittable in \(container)")
        target.click()
    }

    /// Opens Settings (⌘,) on `tab` (its sidebar row by id `settings-pane-<tab, lowercased, dashes>`: "General", "Hosts",
    /// "Accounts", "Remote access" (titled Remote), "Build queue", "Simulators", "Session naming") and waits for `pane`.
    func openSettings(tab: String, pane: String) {
        app.typeKey(",", modifierFlags: .command)
        let id = "settings-pane-" + tab.lowercased().replacingOccurrences(of: " ", with: "-")
        let row = element(id)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no Settings tab named \(tab)")
        row.click()
        XCTAssertTrue(element(pane).waitForExistence(timeout: 10))
    }

    /// Adds the harness `remote` as host `name` from File > Add Host… through the real pairing path, approving on the
    /// remote, and waits for the sheet to close.
    func addAndPairRemote(_ remote: TestDaemon, name: String = "Studio") async throws {
        app.menuBars.menuBarItems["File"].click()
        let item = app.menuItems["Add Host…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
        let nameField = element("add-host-name")
        XCTAssertTrue(nameField.waitForExistence(timeout: 10))
        nameField.click()
        nameField.typeText(name)
        let urlField = element("add-host-url")
        urlField.click()
        urlField.typeText(remote.remoteURL.absoluteString)
        element("add-host-connect").click()
        XCTAssertTrue(element("add-host-code").waitForExistence(timeout: 20))
        _ = try await remote.approveNextPairing()
        XCTAssertTrue(element("add-host-code").waitForNonExistence(timeout: 20))
    }

    /// Picks `name` in the Settings host picker (`settings-host-picker`, rows `settings-host-<name>`).
    func pickSettingsHost(_ name: String) {
        let picker = element("settings-host-picker")
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "no Settings host picker")
        picker.click()
        let row = app.menuItems["settings-host-\(name)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no picker row for \(name)")
        row.click()
    }

    /// Closes the Settings window showing `pane` by its close button (⌘W doesn't reach it reliably) and waits for the
    /// pane to go.
    func closeSettings(pane: String) {
        let window = app.windows.containing(.any, identifier: pane).firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5), "no window shows \(pane)")
        let close = window.buttons[XCUIIdentifierCloseWindow]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "the Settings window has no close button")
        close.click()
        waitUntilGone(pane)
    }
}
