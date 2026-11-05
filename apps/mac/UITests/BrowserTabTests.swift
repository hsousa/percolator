import PercolatorClient
import PercolatorProtocol
import XCTest

final class BrowserTabTests: PercolatorUITestCase {
    /// New Browser Tab from the Add menu, an address typed into its focused field: the page loads, the tab shows the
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

        element("toolbar-add").click()
        XCTAssertTrue(element("add-browser").waitForExistence(timeout: 5), "the Add menu didn't open")
        element("add-browser").click()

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

    /// A dev server started in a session's terminal (#257) is listed in the empty tab and the Dev servers popover;
    /// picking it loads it in the tab; once its process is gone the popover says no servers run.
    ///
    /// `FixtureHTTPServer` lives in this test process, which no session owns: the server runs under the terminal's
    /// scripted shell instead, a `/usr/bin/nc` loop answering one fixed page (python may be absent on the VM).
    func testADevServerInASessionTerminalIsListedAndOpens() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        let port = TestDaemon.freeLoopbackPort()
        let body = "<!doctype html><html><head><title>Dev Server Fixture</title></head><body>dev</body></html>"
        let head = "HTTP/1.1 200 OK\\r\\nContent-Type: text/html\\r\\nContent-Length: \(body.utf8.count)\\r\\nConnection: close\\r\\n\\r\\n"
        // Once the sentinel exists the `nc` loop (a background job) is stopped and its `nc` killed, wherever it is blocked;
        // the terminal's shell stays.
        let sentinel = daemon.home.appending(path: "stop-dev-server")
        try daemon.scriptTerminalShell("""
        stty -echo
        print -r -- READY
        response=$'\(head)\(body)'
        ( while [[ ! -e '\(sentinel.path)' ]]; do
          print -rn -- "$response" | /usr/bin/nc -l 127.0.0.1 \(port) > /dev/null || sleep 0.2
        done ) &
        loop=$!
        while [[ ! -e '\(sentinel.path)' ]]; do sleep 0.2; done
        while kill -0 $loop 2> /dev/null; do /usr/bin/pkill -P $loop; sleep 0.2; done
        while true; do sleep 1; done
        """)
        let (client, _) = try await daemon.connect()
        // Teardown blocks run last-added first: the terminal (its shell and `nc` loop) closes before the client, also
        // when an assertion ends the test early. Closing an already closed terminal is ignored.
        addTeardownBlock { await client.close() }
        let work = try XCTUnwrap(seed.sessions.first { $0.name == "work" })
        let terminal = try await client.openTerminal(session: work.id, cols: 80, rows: 24)
        addTeardownBlock { try? await client.closeTerminal(terminal.id) }

        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        element("toolbar-add").click()
        XCTAssertTrue(element("add-browser").waitForExistence(timeout: 5), "the Add menu didn't open")
        element("add-browser").click()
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

        // Only the server process exits (the terminal and its shell stay): the server leaves the list.
        try Data().write(to: sentinel)
        element("browser-servers-button").click()
        XCTAssertTrue(app.popovers.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(element("browser-servers-empty").waitForExistence(timeout: 30), "the gone server is still listed")
        waitUntilGone(row)
    }

    /// #263: the tab's ⋯ > Appearance overrides the page's `prefers-color-scheme` live (the page titles itself after the
    /// media query on each `change`); System gives the page back the app's own scheme.
    func testTheAppearanceMenuOverridesThePagesColorScheme() async throws {
        let server = try FixtureHTTPServer(html: """
        <!doctype html><html><head><title>start</title><script>
        const q = matchMedia('(prefers-color-scheme: dark)');
        const show = () => { document.title = q.matches ? 'Scheme dark' : 'Scheme light'; };
        show(); q.addEventListener('change', show);
        </script></head><body>scheme</body></html>
        """)
        try await server.start()
        addTeardownBlock { server.stop() }
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        element("toolbar-add").click()
        XCTAssertTrue(element("add-browser").waitForExistence(timeout: 5), "the Add menu didn't open")
        element("add-browser").click()
        let field = element("browser-url-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(server.url + "\r")

        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-browser:")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        let light = tab.staticTexts["Scheme light"], dark = tab.staticTexts["Scheme dark"]
        // The app's own scheme is the machine's (light or dark): whichever the page shows first is what System restores.
        for _ in 0..<40 where !light.exists && !dark.exists {
            _ = light.waitForExistence(timeout: 0.5)
        }
        let systemIsDark = dark.exists
        XCTAssertTrue(systemIsDark || light.exists, "the page didn't title itself after its color scheme")

        // The override opposite the app's scheme last, so both it and System visibly flip the page.
        for (title, shown) in systemIsDark ? [("Dark", dark), ("Light", light)] : [("Light", light), ("Dark", dark)] {
            pickAppearance(title)
            XCTAssertTrue(shown.waitForExistence(timeout: 10), "\(title) didn't reach the page's prefers-color-scheme")
        }
        pickAppearance("System")
        XCTAssertTrue((systemIsDark ? dark : light).waitForExistence(timeout: 10), "System didn't give the page the app's scheme back")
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
