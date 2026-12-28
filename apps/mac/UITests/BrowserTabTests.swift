import PercolatorClient
import PercolatorProtocol
import XCTest

/// Browser tabs are the daemon browser host's page (#320): the toolbar (URL bar, Dev servers, ⋯ menu) acts on the
/// daemon's tab. Needs the embedded host (`Contents/Helpers/Percolator Browser Host.app`, absent when CEF couldn't be
/// fetched): skipped otherwise.
final class BrowserTabTests: PercolatorUITestCase {
    override var requiresBrowserHost: Bool { true }

    /// A browser tab from the toolbar's +, an address typed into its focused field: the page loads, the tab shows the
    /// page's title, and the daemon keeps the committed URL and title (what a relaunch or a second client restores).
    func testABrowserTabLoadsALocalPageAndTheDaemonKeepsItsURLAndTitle() async throws {
        let server = try FixtureHTTPServer(html: "<!doctype html><html><head><title>Browser Fixture</title></head><body><p>Fixture body</p></body></html>")
        try await server.start()
        addTeardownBlock { server.stop() }
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))

        addTab("browser")

        let field = element("browser-url-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(element("browser-empty").waitForExistence(timeout: 5), "a new tab shows its empty state")
        let focused = NSPredicate { object, _ in
            (object as? XCUIElement)?.value(forKey: "hasKeyboardFocus") as? Bool == true
        }
        let focusExpectation = XCTNSPredicateExpectation(predicate: focused, object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [focusExpectation], timeout: 5), .completed, "a new tab's address field has keyboard focus without a click")
        field.typeText(server.url + "\r")

        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-browser:")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        XCTAssertTrue(tab.staticTexts["Browser Fixture"].waitForExistence(timeout: 20), "the tab shows the page title")

        let stored = try await daemon.poll("the daemon keeps the tab's URL and title", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.name == "work" }?.browserTabs?.first { $0.title == "Browser Fixture" }
        }
        XCTAssertEqual(stored.url, server.url)
    }

    /// #931 (ADR 0022): a local file path typed into the address field opens as its rendered `file://` page; a path with
    /// no file behind it shows the daemon's refusal.
    func testALocalFilePathTypedInTheAddressFieldRendersAndAMissingOneIsAnError() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "percolator-931-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appending(path: "index.html")
        try Data("<!doctype html><html><head><title>Local File Fixture</title></head><body><p>Local body</p></body></html>".utf8).write(to: page)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        addTab("browser")

        let field = element("browser-url-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(page.path(percentEncoded: false) + "\r")
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-browser:")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        XCTAssertTrue(tab.staticTexts["Local File Fixture"].waitForExistence(timeout: 20), "the file's page rendered and named the tab")
        let stored = try await daemon.poll("the daemon keeps the tab's file URL", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.name == "work" }?.browserTabs?.first { $0.title == "Local File Fixture" }
        }
        XCTAssertTrue(stored.url.hasPrefix("file:///") && stored.url.hasSuffix("/index.html"), stored.url)
        let showsFileURL = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", stored.url), object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [showsFileURL], timeout: 5), .completed, "the focused field shows the resolved file URL")

        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(folder.appending(path: "gone.html").path(percentEncoded: false) + "\r")
        let alert = app.sheets.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "a missing file is an error")
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "value CONTAINS 'No file at' OR label CONTAINS 'No file at'")).firstMatch.exists,
                      "the error names the missing file")
        alert.buttons["OK"].click()
    }

    /// A dev server started in a session's terminal (#257) is listed in the empty tab and the Dev servers popover;
    /// picking it loads it in the tab; once its process is gone the popover says no servers run and its button goes.
    ///
    /// `FixtureHTTPServer` lives in this test process, which no session owns: the server runs under the terminal's
    /// scripted shell instead, a `/usr/bin/perl` one-liner answering one fixed page (python may be absent on the VM). It
    /// binds port 0 and writes the port it got to a file the test reads: `nc -l` needs a number picked beforehand, and a
    /// "free" port found first is anyone's by the time the server binds it (#777).
    func testADevServerInASessionTerminalIsListedAndOpens() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        let body = "<!doctype html><html><head><title>Dev Server Fixture</title></head><body>dev</body></html>"
        let head = "HTTP/1.1 200 OK\\r\\nContent-Type: text/html\\r\\nContent-Length: \(body.utf8.count)\\r\\nConnection: close\\r\\n\\r\\n"
        // Once the sentinel exists the server (a background job) is killed; the terminal's shell stays. A connection that
        // sends nothing for 2 s (a browser's idle preconnect) is closed unanswered, so it never holds up the real request.
        let sentinel = daemon.home.appending(path: "stop-dev-server")
        let portFile = daemon.home.appending(path: "dev-server-port")
        try daemon.scriptTerminalShell("""
        stty -echo
        print -r -- READY
        response=$'\(head)\(body)'
        /usr/bin/perl -MIO::Socket::INET -e '
          my $server = IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => 0, Listen => 5) or die "listen: $!";
          open(my $out, ">", "$ARGV[0].tmp") or die "port file: $!";
          print $out $server->sockport;
          close($out);
          rename("$ARGV[0].tmp", $ARGV[0]) or die "port file: $!";
          $SIG{PIPE} = "IGNORE";
          while (my $client = $server->accept) {
            my $bits = ""; vec($bits, fileno($client), 1) = 1;
            my $request = "";
            sysread($client, $request, 65536) if select($bits, undef, undef, 2);
            print $client $ARGV[1] if length($request);
            close($client);
          }
        ' '\(portFile.path)' "$response" &
        server=$!
        while [[ ! -e '\(sentinel.path)' ]]; do sleep 0.2; done
        kill $server
        wait $server 2> /dev/null
        while true; do sleep 1; done
        """)
        let (client, _) = try await daemon.connect()
        // Teardown blocks run last-added first: the terminal (its shell and server) closes before the client, also
        // when an assertion ends the test early. Closing an already closed terminal is ignored.
        addTeardownBlock { await client.close() }
        let work = try XCTUnwrap(seed.sessions.first { $0.name == "work" })
        let terminal = try await client.openTerminal(session: work.id, cols: 80, rows: 24)
        addTeardownBlock { try? await client.closeTerminal(terminal.id) }
        // Written whole (renamed into place) once the server listens.
        let port = try await daemon.poll("the dev server's port file", timeout: .seconds(20)) {
            (try? String(contentsOf: portFile, encoding: .utf8)).flatMap { UInt16($0) }
        }

        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        addTab("browser")
        XCTAssertTrue(element("browser-empty").waitForExistence(timeout: 10))

        let row = "browser-server-\(port)"
        XCTAssertTrue(element(row).waitForExistence(timeout: 30), "the empty tab lists the terminal's server")

        // The popover lists it too; nothing opens until a row is picked.
        element("browser-servers-button").click()
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), "the Dev servers popover didn't open")
        XCTAssertTrue(popover.descendants(matching: .any).matching(identifier: row).firstMatch.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: popover)
        XCTAssertEqual(XCTWaiter().wait(for: [closed], timeout: 5), .completed, "the popover didn't close")

        element(row).click()
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-browser:")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        XCTAssertTrue(tab.staticTexts["Dev Server Fixture"].waitForExistence(timeout: 20), "the server's page loaded in the tab")

        // Only the server process exits (the terminal and its shell stay): the server leaves the open popover's list, and
        // the button goes once the popover closes.
        element("browser-servers-button").click()
        XCTAssertTrue(app.popovers.firstMatch.waitForExistence(timeout: 5))
        try Data().write(to: sentinel)
        XCTAssertTrue(element("browser-servers-empty").waitForExistence(timeout: 30), "the gone server is still listed")
        waitUntilGone(row)
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("browser-servers-button")
    }

    /// Opens a browser tab in session "work" on `server`'s page.
    private func openTab(on server: FixtureHTTPServer) async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        addTab("browser")
        let field = element("browser-url-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(server.url + "\r")
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-browser:")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
    }

    /// The last `/e/scheme/<dark|light>` the page reported (it reports on load and on each `change`), polled.
    private func scheme(_ server: FixtureHTTPServer, equals expected: String? = nil) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if let last = server.requestPaths.last(where: { $0.hasPrefix("/e/scheme/") }) {
                let value = String(last.dropFirst("/e/scheme/".count))
                if expected == nil || value == expected { return value }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("no scheme report\(expected.map { " of \($0)" } ?? ""); saw \(server.requestPaths)")
        throw HarnessError.timedOut("scheme")
    }

    /// #263, #320: the tab's ⋯ > Appearance overrides the page's `prefers-color-scheme` live (the page reports the media
    /// query on load and on each `change`); System gives the page back the scheme it started with.
    func testTheAppearanceMenuOverridesThePagesColorScheme() async throws {
        let server = try FixtureHTTPServer(html: """
        <!doctype html><html><head><title>Scheme Fixture</title><script>
        const q = matchMedia('(prefers-color-scheme: dark)');
        const show = () => fetch('/e/scheme/' + (q.matches ? 'dark' : 'light')).catch(() => {});
        show(); q.addEventListener('change', show);
        </script></head><body>scheme</body></html>
        """)
        try await server.start()
        addTeardownBlock { server.stop() }
        try await openTab(on: server)
        let initial = try await scheme(server)

        pickAppearance("Dark")
        _ = try await scheme(server, equals: "dark")
        pickAppearance("Light")
        _ = try await scheme(server, equals: "light")
        pickAppearance("System")
        _ = try await scheme(server, equals: initial)

        // The daemon keeps the override (what a relaunch or a second client restores).
        pickAppearance("Dark")
        let stored = try await daemon.poll("the daemon keeps the tab's appearance", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.name == "work" }?.browserTabs?.first { $0.appearance == .dark }
        }
        XCTAssertEqual(stored.appearance, .dark)
    }

    /// #1666: ⋯ > Keep Awake turns on and off for the tab, and the daemon keeps it.
    func testTheMenuKeepsATabAwake() async throws {
        let server = try FixtureHTTPServer(html: "<!doctype html><title>Awake Fixture</title>awake")
        try await server.start()
        addTeardownBlock { server.stop() }
        try await openTab(on: server)
        for on in [true, false] {
            element("browser-menu").click()
            let item = element("browser-menu-keep-awake")
            XCTAssertTrue(item.waitForExistence(timeout: 5), "the ⋯ menu has no Keep Awake")
            item.click()
            _ = try await daemon.poll("keepAwake \(on)", timeout: .seconds(10)) {
                try await self.daemon.sessions().first { $0.name == "work" }?.browserTabs?.first { ($0.keepAwake == true) == on }
            }
        }
    }

    /// #320: ⋯ > Clear Cookies and Storage for <site>… asks first, naming the site and saying it applies to every
    /// project; Cancel changes nothing, Clear reports the outcome inline.
    func testClearingASitesCookiesAndStorageAsksFirstNamingTheSite() async throws {
        let server = try FixtureHTTPServer(html: "<!doctype html><html><head><title>Clear Fixture</title></head><body>x</body></html>")
        try await server.start()
        addTeardownBlock { server.stop() }
        try await openTab(on: server)
        // The page is on 127.0.0.1: loopback aliases are one site, `localhost` (ADR 0024).
        let site = "localhost"

        element("browser-menu").click()
        let item = element("browser-menu-clear")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the ⋯ menu has no Clear item")
        XCTAssertTrue(item.label.contains(site) || item.title.contains(site), "the item names the site")
        item.click()
        let dialog = app.sheets.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5), "no confirmation")
        XCTAssertTrue(dialog.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", site, site)).firstMatch.exists,
                      "the confirmation names the site")
        XCTAssertTrue(dialog.staticTexts.matching(NSPredicate(format: "value CONTAINS 'every project' OR label CONTAINS 'every project'")).firstMatch.exists,
                      "the confirmation says it reaches every project")
        let cancel = element("browser-clear-cancel").exists ? element("browser-clear-cancel") : dialog.buttons["Cancel"]
        cancel.click()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: dialog)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, "Cancel didn't close the confirmation")
        XCTAssertFalse(element("browser-clear-cleared").exists)

        element("browser-menu").click()
        XCTAssertTrue(element("browser-menu-clear").waitForExistence(timeout: 5))
        element("browser-menu-clear").click()
        XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 5))
        let confirm = element("browser-clear-confirm").exists ? element("browser-clear-confirm") : app.sheets.firstMatch.buttons["Clear cookies and storage"]
        confirm.click()
        XCTAssertTrue(element("browser-clear-cleared").waitForExistence(timeout: 30), "the clear's outcome isn't shown")
    }

    /// #417: ⋯ > Show Web Inspector docks the tab's DevTools inspector below the page (its own live surface, the daemon
    /// reports it open); Hide Web Inspector removes it and the daemon closes it.
    func testTheMenuDocksTheWebInspectorAndHideRemovesIt() async throws {
        let server = try FixtureHTTPServer(html: "<!doctype html><html><head><title>Inspector Fixture</title></head><body>inspect me</body></html>")
        try await server.start()
        addTeardownBlock { server.stop() }
        try await openTab(on: server)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-browser:")).firstMatch
            .staticTexts["Inspector Fixture"].waitForExistence(timeout: 20), "the page loaded")
        XCTAssertFalse(element("browser-inspector-surface").exists)

        element("browser-menu").click()
        let show = element("browser-menu-inspector")
        XCTAssertTrue(show.waitForExistence(timeout: 5), "the ⋯ menu has no Web Inspector item")
        XCTAssertTrue(show.title.contains("Show") || show.label.contains("Show"))
        show.click()

        let surface = element("browser-inspector-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 20), "the inspector isn't docked")
        XCTAssertTrue(element("browser-inspector-divider").exists)
        XCTAssertTrue(element("browser-host-surface").exists, "the page stays above it")
        let live = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'live'"), object: surface)
        XCTAssertEqual(XCTWaiter().wait(for: [live], timeout: 30), .completed, "the inspector surface shows no context")
        _ = try await daemon.poll("the daemon has the inspector open", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.name == "work" }?.browserTabs?.first { $0.inspector != nil }
        }

        element("browser-menu").click()
        let hide = element("browser-menu-inspector")
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        XCTAssertTrue(hide.title.contains("Hide") || hide.label.contains("Hide"))
        hide.click()
        waitUntilGone("browser-inspector-surface")
        XCTAssertFalse(element("browser-inspector-divider").exists)
        _ = try await daemon.poll("the daemon closed the inspector", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.name == "work" }?.browserTabs?.first { $0.inspector == nil }
        }
    }

    /// ⋯ > Appearance > `title` (by id, else by title).
    private func pickAppearance(_ title: String) {
        element("browser-menu").click()
        let submenuByID = element("browser-menu-appearance")
        let submenu = submenuByID.waitForExistence(timeout: 5) ? submenuByID : app.menuItems["Appearance"]
        XCTAssertTrue(submenu.waitForExistence(timeout: 5), "the ⋯ menu has no Appearance")
        submenu.click()
        let byID = element("browser-menu-appearance-\(title.lowercased())")
        let item = byID.waitForExistence(timeout: 5) ? byID : submenu.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Appearance has no \(title)")
        item.click()
    }
}
