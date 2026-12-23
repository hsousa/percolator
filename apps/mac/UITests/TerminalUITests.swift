import PercolatorClient
import PercolatorProtocol
import XCTest

final class TerminalUITests: PercolatorUITestCase {
    func testANewTerminalShowsTheShellsOutputAndTakesTyping() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        newTerminal()
        let surface = element("terminal-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 30)) // the first terminal captures the shell environment

        // The harness shell prints READY, then echoes input (`exec cat`).
        let ready = NSPredicate(format: "value CONTAINS 'READY'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: ready, object: surface)], timeout: 20), .completed)

        surface.click()
        app.typeText("ping\n")
        let echoed = NSPredicate(format: "value CONTAINS 'ping'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: echoed, object: surface)], timeout: 20), .completed)

        // The keystrokes really reached the daemon's terminal, not just the view.
        let (client, welcome) = try await daemon.connect()
        defer { Task { await client.close() } }
        let terminal = try XCTUnwrap(welcome.snapshot.sessions.first { $0.id == seed.sessions[0].id }?.terminals.first)
        let (_, events) = try await client.subscribe(terminal: terminal.id)
        var seen = ""
        for await event in events {
            if case .output(let data) = event { seen += String(decoding: data, as: UTF8.self) }
            if seen.contains("ping") { break }
        }
        XCTAssertTrue(seen.contains("ping"))
    }

    func testTheAddMenuOffersATerminalAndTheDiff() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        addTab("diff")
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))

        addTab("terminal")
        XCTAssertTrue(element("terminal-surface").waitForExistence(timeout: 30))
    }

    /// #1393: the tab names the program in the terminal's foreground, and stops when it ends.
    func testATerminalTabNamesTheProgramItRuns() async throws {
        // The script has no job control, so a child would share its group and the daemon would name the script: `cat`
        // takes the shell's place, named by `exec -a`. It prints READY itself: output is what makes the daemon look.
        try daemon.scriptTerminalShell("stty -echo\nexec -a nvim cat <(print -r -- READY) -")
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        let terminal = try await client.openTerminal(session: seed.sessions[0].id, cols: 80, rows: 24)
        _ = try await client.applyLayout(.setCollapsed(.bottom, false), to: seed.sessions[0].id)

        launchApp()
        selectRoot(timeout: 20)
        let tab = element("tab-\(Surface.terminal(terminal.id).id)")
        XCTAssertTrue(tab.waitForExistence(timeout: 30))
        let running = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH ', running nvim'"), object: tab)
        XCTAssertEqual(XCTWaiter().wait(for: [running], timeout: 20), .completed, tab.label)

        if !tab.isSelected { tab.click() }
        let surface = element("terminal-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 30))
        surface.click()
        app.typeKey("d", modifierFlags: .control)
        let ended = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT label CONTAINS 'nvim'"), object: tab)
        XCTAssertEqual(XCTWaiter().wait(for: [ended], timeout: 20), .completed, tab.label)
    }

    func testAnExitedShellOffersRestart() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        let terminal = try await client.openTerminal(session: seed.sessions[0].id, cols: 80, rows: 24)
        // Input needs a stream (`sendInput` throws `notSubscribed` without one). Wait for READY so `cat` is reading, then
        // ^D ends `cat`, so the shell exits; wait for that before the app launches.
        let (_, events) = try await client.subscribe(terminal: terminal.id)
        var seen = ""
        var sentEOF = false
        var ended: TerminalNoticeKind?
        for await event in events {
            switch event {
            case .output(let data): seen += String(decoding: data, as: UTF8.self)
            case .ended(let kind): ended = kind
            }
            if ended != nil { break }
            if !sentEOF, seen.contains("READY") {
                try await client.sendInput(Data("\u{4}".utf8), to: terminal.id)
                sentEOF = true
            }
        }
        XCTAssertEqual(ended, .exited)
        // A new session's layout has its empty bottom region collapsed, and the daemon adds the terminal's tab
        // there without un-collapsing it (the app's own New Terminal reveals the panel): reveal it as the app would.
        _ = try await client.applyLayout(.setCollapsed(.bottom, false), to: seed.sessions[0].id)

        launchApp()
        selectRoot(timeout: 20)
        // The exited terminal is the session's only bottom tab, so it is selected by default (`SurfaceSelection.resolved`
        // picks a region's first tab); select it anyway if a stored selection says otherwise.
        let tab = element("tab-\(Surface.terminal(terminal.id).id)")
        XCTAssertTrue(tab.waitForExistence(timeout: 30))
        if !tab.isSelected { tab.click() }
        XCTAssertTrue(element("terminal-exited").waitForExistence(timeout: 30))
        element("terminal-restart").click()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("terminal-exited"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 20), .completed)
    }
}
