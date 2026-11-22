import AppKit
import PercolatorClient
import PercolatorProtocol
import XCTest

/// Add Host from an invitation link against a second harness daemon (`remote`, remote access on a loopback port): the
/// harness opens the invitation over `remote`'s local socket (`invitation.create`, as Settings > Remote access > Pair a
/// device… would) and the app pairs from its link through the real WebSocket + Noise path, with no code.
///
/// - Used: a harness device redeems the invitation first (`redeemInvitation`), so the app's attempt is the second.
/// - Expired: a real expiry takes the invitation's 5 minutes, so the test cancels the invitation and gives the link a
///   past expiry; the sheet warns but connects (the host decides), and the host answers `invitationInvalid` for a
///   cancelled invitation (an expired one would be `invitationExpired`, covered by the unit tests' copy).
/// - Wrong Mac: the invitation's routes and token with another host key, so the live remote presents a key the link
///   doesn't name.
/// - Unreachable: the invitation's key and token with a route nobody listens on.
final class InvitationUITests: PercolatorUITestCase {
    nonisolated private static let hostName = "Studio"
    private var remote: TestDaemon!

    override func setUp() async throws {
        try await super.setUp()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        remote = try await startRemoteDaemon()
        _ = try await remote.seed(projectName: "remote", sessions: ["remote-main"])
    }

    // MARK: Helpers

    /// File > Add Host… (⇧⌘H).
    private func openAddHostFromMenu() {
        app.menuBars.menuBarItems["File"].click()
        let item = app.menuItems["Add Host…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
    }

    /// The sheet's "Invitation link" segment.
    private func chooseLinkMode() {
        let picker = element("add-host-mode")
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        let radio = picker.radioButtons["Invitation link"]
        let segment = radio.exists ? radio : picker.buttons["Invitation link"]
        XCTAssertTrue(segment.waitForExistence(timeout: 5), "no Invitation link segment")
        segment.click()
        XCTAssertTrue(element("add-host-link").waitForExistence(timeout: 5))
    }

    /// Pastes `text` into the link field (typing a long link is slow and gains nothing).
    private func pasteLink(_ text: String) {
        let field = element("add-host-link")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        app.typeKey("v", modifierFlags: .command)
    }

    /// Replaces the prefilled name.
    private func setName(_ name: String) {
        let field = element("add-host-name")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        app.typeKey("a", modifierFlags: .command)
        field.typeText(name)
    }

    private func waitForError(containing text: String, timeout: TimeInterval = 20) {
        let error = element("add-host-error")
        XCTAssertTrue(error.waitForExistence(timeout: timeout), "no error shown")
        let matches = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", text, text), object: error
        )
        XCTAssertEqual(XCTWaiter().wait(for: [matches], timeout: 10), .completed, "error is \"\(error.label)\"")
    }

    /// `invitation`'s link with other routes and/or another expiry.
    private func link(_ invitation: Invitation, urls: [String]? = nil, expiresAt: Date? = nil) throws -> String {
        var link = try PairingLink.parse(invitation.link)
        if let urls { link.urls = urls }
        if let expiresAt { link.expiresAt = expiresAt }
        return try link.formatted()
    }

    /// Holds `check` for `duration` seconds (polling): proves something doesn't happen within a bounded time.
    private func stays(for duration: TimeInterval, _ check: () async throws -> Bool) async rethrows -> Bool {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            guard try await check() else { return false }
            // Cancelled before the window ran out: nothing proven.
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return false }
        }
        return true
    }

    /// Pairs `remote` from a fresh invitation, as the person would, and waits for its project.
    private func pairFromLink() async throws {
        let invitation = try await remote.createInvitation()
        openAddHostFromMenu()
        chooseLinkMode()
        pasteLink(invitation.link)
        XCTAssertTrue(element("add-host-preview").waitForExistence(timeout: 10))
        setName(Self.hostName)
        app.buttons["add-host-connect"].click()
        XCTAssertTrue(element("add-host-cancel").waitForNonExistence(timeout: 30), "the sheet didn't close once paired")
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))
    }

    /// An opened link never opens a window: one main window (one sidebar header for `demo`), at most one Add Host.
    private func assertOneWindow(file: StaticString = #filePath, line: UInt = #line) {
        let headers = app.descendants(matching: .any).matching(identifier: "project-header-demo").count
        XCTAssertEqual(headers, 1, "a second main window opened (\(headers) project-header-demo)", file: file, line: line)
        let sheets = app.descendants(matching: .any).matching(identifier: "add-host-link").count
        XCTAssertLessThanOrEqual(sheets, 1, "\(sheets) Add Host sheets", file: file, line: line)
        let windows = app.windows.matching(NSPredicate(format: "identifier BEGINSWITH 'main'")).count
        XCTAssertLessThanOrEqual(windows, 1, "\(windows) main windows", file: file, line: line)
    }

    private func launchShowingThisMac() {
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        assertOnlyThisMacInHostPopover("one host: the footer lists only This Mac")
    }

    /// Hands `url` to the running app the way Launch Services does for a link the person clicks. Not XCUI's
    /// `app.open(_:)`: it launches a second instance of the app (XCUI then talks to that one, an empty window that is
    /// never active, while the URL goes to the first), which failed these tests in the VM lane (#185).
    private func openLink(_ url: URL) async throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.butitworks.percolator.debug")
        let bundleURL = try XCTUnwrap(running.first?.bundleURL, "the app isn't running")
        XCTAssertEqual(running.count, 1, "one instance of the app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await NSWorkspace.shared.open([url], withApplicationAt: bundleURL, configuration: configuration)
    }

    // MARK: Tests

    func testValidLinkPreviewsThenPairsWithoutACode() async throws {
        let invitation = try await remote.createInvitation()
        launchShowingThisMac()
        openAddHostFromMenu()
        XCTAssertTrue(element("add-host-e2ee").waitForExistence(timeout: 10), "the E2EE notice shows in Address mode")
        chooseLinkMode()
        XCTAssertTrue(element("add-host-e2ee").exists, "and in link mode")
        XCTAssertFalse(app.buttons["add-host-connect"].isEnabled, "no link yet: Connect is off")
        pasteLink(invitation.link)

        XCTAssertTrue(element("add-host-preview").waitForExistence(timeout: 10))
        let addresses = element("add-host-preview-addresses")
        XCTAssertTrue(addresses.waitForExistence(timeout: 5))
        XCTAssertTrue("\(addresses.label) \(addresses.value ?? "")".contains("1 address"), "addresses: \(addresses.label)")
        XCTAssertTrue(element("add-host-preview-key").exists)
        XCTAssertTrue(element("add-host-preview-host").exists)
        XCTAssertFalse(element("add-host-expired").exists)
        XCTAssertTrue(app.buttons["add-host-connect"].isEnabled)
        setName(Self.hostName)

        app.buttons["add-host-connect"].click()
        // Never a code: the key came from the link.
        let started = Date()
        while Date().timeIntervalSince(started) < 30, element("add-host-cancel").exists {
            XCTAssertFalse(element("add-host-code").exists, "a link pairs without a code")
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertFalse(element("add-host-cancel").exists, "the sheet didn't close once paired")
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))
        XCTAssertTrue(waitForSavedRemoteHosts(1), "the paired host isn't saved")
        let devices = try await remote.pairedDevices()
        XCTAssertEqual(devices.count, 1)
    }

    func testUsedLinkSaysAlreadyUsedAndRemovesTheHost() async throws {
        let invitation = try await remote.createInvitation()
        let first = remote.redeemInvitation(try PairingLink.parse(invitation.link), deviceName: "Laptop")
        _ = try await first.link()
        first.cancel()

        launchShowingThisMac()
        openAddHostFromMenu()
        chooseLinkMode()
        pasteLink(invitation.link)
        XCTAssertTrue(element("add-host-preview").waitForExistence(timeout: 10))
        setName(Self.hostName)
        app.buttons["add-host-connect"].click()

        waitForError(containing: "Already used")
        XCTAssertFalse(element("add-host-code").exists)
        XCTAssertTrue(waitForSavedRemoteHosts(0), "the refused host was removed again")
        element("add-host-cancel").click()
        XCTAssertTrue(element("add-host-link").waitForNonExistence(timeout: 10))
        assertOnlyThisMacInHostPopover()
    }

    func testExpiredLookingLinkWarnsAndTheHostDecides() async throws {
        let invitation = try await remote.createInvitation()
        try await remote.cancelInvitation(invitation.id)
        let text = try link(invitation, expiresAt: Date().addingTimeInterval(-60))

        launchShowingThisMac()
        openAddHostFromMenu()
        chooseLinkMode()
        pasteLink(text)
        XCTAssertTrue(element("add-host-expired").waitForExistence(timeout: 10), "an expired-looking link warns")
        XCTAssertTrue(app.buttons["add-host-connect"].isEnabled, "the host decides: Connect stays")
        setName(Self.hostName)
        app.buttons["add-host-connect"].click()

        // The host answers invitationInvalid for a cancelled invitation. A real 5-minute expiry (invitationExpired) can't
        // be shortened for the harness daemon: its copy is covered by the unit tests only (AddHostLinkTests).
        waitForError(containing: "didn't accept this invitation")
        XCTAssertTrue(waitForSavedRemoteHosts(0), "the refused host was removed again")
        element("add-host-cancel").click()
        XCTAssertTrue(element("add-host-link").waitForNonExistence(timeout: 10))
        assertOnlyThisMacInHostPopover()
    }

    func testOpenedLinkPrefillsAddHostAndDoesNotConnect() async throws {
        let invitation = try await remote.createInvitation()
        launchShowingThisMac()
        let url = try XCTUnwrap(URL(string: invitation.link))
        try await openLink(url)

        let field = element("add-host-link")
        XCTAssertTrue(field.waitForExistence(timeout: 15), "opening the link didn't show Add Host")
        let prefilled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", invitation.link), object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [prefilled], timeout: 10), .completed, "the link field isn't prefilled")
        XCTAssertTrue(element("add-host-preview").waitForExistence(timeout: 5))
        assertOneWindow()
        // Nothing connects by itself: no host added and no device paired, for a few seconds after the sheet showed.
        let unchanged = try await stays(for: 3) {
            guard savedRemoteHostNames().isEmpty else { return false }
            return try await remote.pairedDevices().isEmpty
        }
        XCTAssertTrue(unchanged, "opening the link connected by itself")
        element("add-host-cancel").click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10))
    }

    /// An opened link waits for another sheet (Add Project): Add Host doesn't replace it, and shows once it closes (#181).
    func testOpenedLinkWaitsForAnotherSheet() async throws {
        let invitation = try await remote.createInvitation()
        launchShowingThisMac()
        element("sidebar-add-menu").click()
        element("sidebar-add-project").click()
        XCTAssertTrue(element("palette-add-project-list").waitForExistence(timeout: 10))
        try await openLink(try XCTUnwrap(URL(string: invitation.link)))

        let waited = await stays(for: 3) {
            element("palette-add-project-list").exists && !element("add-host-link").exists
        }
        XCTAssertTrue(waited, "the link replaced Add Project instead of waiting")
        assertOneWindow()

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("palette-add-project-list").waitForNonExistence(timeout: 10))
        let field = element("add-host-link")
        XCTAssertTrue(field.waitForExistence(timeout: 15), "the link didn't show Add Host once Add Project closed")
        let prefilled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", invitation.link), object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [prefilled], timeout: 10), .completed, "the link field isn't prefilled")
        assertOneWindow()
    }

    func testOpenedMalformedLinkShowsWhy() async throws {
        launchShowingThisMac()
        try await openLink(try XCTUnwrap(URL(string: "percolator-dev://pair?v=9")))
        let error = element("add-host-link-error")
        XCTAssertTrue(error.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["add-host-connect"].isEnabled)
    }

    func testUnreachableLinkKeepsTheSheetWithTryAgain() async throws {
        let invitation = try await remote.createInvitation()
        let text = try link(invitation, urls: ["ws://127.0.0.1:\(TestDaemon.refusingPort)"])

        launchShowingThisMac()
        openAddHostFromMenu()
        chooseLinkMode()
        pasteLink(text)
        XCTAssertTrue(element("add-host-preview").waitForExistence(timeout: 10))
        setName(Self.hostName)
        app.buttons["add-host-connect"].click()

        XCTAssertTrue(app.buttons["add-host-retry"].waitForExistence(timeout: 30), "no Try Again for an unreachable host")
        let message = element("add-host-unreachable")
        XCTAssertTrue(message.exists)
        XCTAssertTrue("\(message.label) \(message.value ?? "")".contains("Couldn't reach"))
        XCTAssertTrue(waitForSavedRemoteHosts(1), "the host stays while the invitation may be good")

        element("add-host-cancel").click()
        XCTAssertTrue(app.buttons["add-host-retry"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(waitForSavedRemoteHosts(0), "cancel removes the host it added")
        assertOnlyThisMacInHostPopover()
    }

    func testLinkForAPairedHostReinvitesIt() async throws {
        launchShowingThisMac()
        try await pairFromLink()
        XCTAssertEqual(hostPopoverRows().keys.sorted(), [Self.hostName, "This Mac"].sorted())

        let again = try await remote.createInvitation()
        openAddHostFromMenu()
        chooseLinkMode()
        pasteLink(again.link)
        XCTAssertTrue(element("add-host-known").waitForExistence(timeout: 10), "a known key says it re-invites")
        XCTAssertFalse(element("add-host-name").exists, "a re-invited host keeps its name")
        app.buttons["add-host-connect"].click()
        XCTAssertTrue(element("add-host-cancel").waitForNonExistence(timeout: 30), "the sheet didn't close once connected")
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))

        openSettings(tab: "Hosts", pane: "hosts-pane")
        let row = element("hosts-row-\(Self.hostName)")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the host is kept, under its name")
        let connected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'Connected' OR value CONTAINS 'Connected'"), object: row
        )
        XCTAssertEqual(XCTWaiter().wait(for: [connected], timeout: 20), .completed)
        let devices = try await remote.pairedDevices()
        XCTAssertEqual(devices.count, 1, "still one paired device")
    }

    func testLinkWithAnotherKeySaysWrongMacAnswered() async throws {
        let invitation = try await remote.createInvitation()
        var tampered = try PairingLink.parse(invitation.link)
        tampered.hostKey = Data((0..<32).map { UInt8($0) })
        let text = try tampered.formatted()

        launchShowingThisMac()
        openAddHostFromMenu()
        chooseLinkMode()
        pasteLink(text)
        XCTAssertTrue(element("add-host-preview").waitForExistence(timeout: 10))
        setName(Self.hostName)
        app.buttons["add-host-connect"].click()

        waitForError(containing: "Wrong Mac answered")
        XCTAssertTrue(waitForSavedRemoteHosts(0), "the host was removed again")
        element("add-host-cancel").click()
        XCTAssertTrue(element("add-host-link").waitForNonExistence(timeout: 10))
        assertOnlyThisMacInHostPopover()
        let devices = try await remote.pairedDevices()
        XCTAssertTrue(devices.isEmpty, "nothing was sent to the other key")
        let open = try await remote.remoteStatus().invitation
        XCTAssertEqual(open?.id, invitation.id, "the invitation was never presented")
    }
}
