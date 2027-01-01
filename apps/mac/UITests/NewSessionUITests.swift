import AppKit
import PercolatorProtocol
import XCTest

/// New Session in the palette (#866, prompt first #209): ⌘N → type → ↵ creates in the window's project, the draft
/// survives closing the palette, the workspace ▾ step checks out an existing branch, a status bar pick rides the create,
/// the composer's built-ins and the daemon's refusals stay inline, and a first prompt that can't start goes back into the
/// session's composer. The daemon names sessions here (`autoName`); the recorded fake `claude` answers both the turn and
/// the one-shot (`installRecordedFakeClaude`), so no real `claude` ever runs. Text lookups are scoped to the transcript.
final class NewSessionUITests: PercolatorUITestCase {
    /// Five words, so its excerpt (the placeholder name) is the prompt itself.
    private static let prompt = "the keychain crash on launch"

    override func makeDaemon() throws -> TestDaemon { try TestDaemon(autoName: true) }

    /// New Session's toolbar row (#1071), inside its composer's bubble (the window's agent composer has the same ids).
    private func newSessionToolbar() -> XCUIElement {
        newSessionPage().descendants(matching: .any).matching(identifier: "composer")
            .firstMatch.descendants(matching: .any).matching(identifier: "composer-toolbar").firstMatch
    }

    private func newSessionChip() -> XCUIElement {
        newSessionToolbar().descendants(matching: .any).matching(identifier: "composer-settings").firstMatch
    }

    /// Seeds `demo` (+ branches), launches and opens New Session from the header's `+`. `beforeLaunch` runs once the
    /// project is seeded (its root session needs a provider that runs, #893).
    private func openPalette(seedBranches: [String] = [], beforeLaunch: () throws -> Void = {}) async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        for branch in seedBranches { try daemon.seedBranch(branch, in: seed.repo) }
        try beforeLaunch()
        launchApp()
        openNewSession { self.newSessionButton().click() }
    }

    private func transcript() -> XCUIElement { app.scrollViews["transcript"].firstMatch }

    private func reply() -> XCUIElement {
        transcript().staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch
    }

    private func promptBubble() -> XCUIElement {
        transcript().descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'prompt-bubble-'")).firstMatch
    }

    private func waitForWindowTitle(containing text: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title CONTAINS %@", text), object: window)
        XCTAssertEqual(
            XCTWaiter().wait(for: [shown], timeout: timeout), .completed, "window title is \"\(window.title)\", without \"\(text)\"",
            file: file, line: line)
    }

    /// Types `text` and presses ↵ in New Session's composer, without waiting for it to close.
    private func submit(_ text: String) {
        let field = newSessionField()
        field.click()
        field.typeText(text)
        app.typeKey(.return, modifierFlags: [])
    }

    private func expectError(containing text: String, file: StaticString = #filePath, line: UInt = #line) {
        let error = element("palette-new-session-error")
        XCTAssertTrue(error.waitForExistence(timeout: 20), "no error in New Session", file: file, line: line)
        let says = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text), object: error)
        XCTAssertEqual(XCTWaiter().wait(for: [says], timeout: 5), .completed, "the error reads \"\(error.label)\"", file: file, line: line)
        XCTAssertTrue(newSessionPage().exists, "the palette closed", file: file, line: line)
    }

    /// The acceptance path: ⌘N in the window's project, typing goes straight into the composer, ↵ creates.
    func testCommandNTypeReturnCreatesInTheCurrentProject() async throws {
        try installRecordedFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        // The window shows the seeded root session: ⌘N starts in that project.
        selectRoot()
        waitForRootTitle()
        openNewSession()
        XCTAssertEqual(element("palette-new-session-project").label, "demo")
        app.typeText(Self.prompt)
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", Self.prompt), object: newSessionField())
        XCTAssertEqual(XCTWaiter().wait(for: [typed], timeout: 5), .completed, "the composer didn't have focus")
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-new-session", timeout: 20)
        XCTAssertTrue(promptBubble().waitForExistence(timeout: 20), "↵ didn't create the session")
        XCTAssertTrue(element("session-row-\(Self.generatedTitle)").waitForExistence(timeout: 20))
    }

    /// ⌘↵ closes the palette and lists the session; the window stays on the one it showed.
    func testCommandReturnStartsTheSessionInTheBackground() async throws {
        try installRecordedFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot()
        waitForRootTitle()
        openNewSession()
        newSessionField().click()
        newSessionField().typeText(Self.prompt)
        app.typeKey(.return, modifierFlags: .command)
        waitUntilGone("palette-new-session", timeout: 20)
        XCTAssertTrue(element("session-row-\(Self.generatedTitle)").waitForExistence(timeout: 20), "⌘↵ didn't create the session")
        waitForRootTitle()
        XCTAssertFalse(promptBubble().exists, "the window opened the new session")
    }

    /// The composer's Send button creates like ↵ does, clicked anywhere in its circle (not only on the arrow).
    func testTheSendButtonCreatesTheSession() async throws {
        try installRecordedFakeClaude()
        try await openPalette()
        let field = newSessionField()
        field.click()
        field.typeText(Self.prompt)
        let send = newSessionPage().descendants(matching: .any).matching(identifier: "composer-send").firstMatch
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: send)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "send never enabled")
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).click()
        waitUntilGone("palette-new-session", timeout: 20)
        XCTAssertTrue(promptBubble().waitForExistence(timeout: 20), "Send didn't create the session")
    }

    /// ⌘K's New Session opens as a step of the same palette (never a second palette): the root's field gives way to
    /// the page, a click on the palette that no control takes leaves it open, Esc goes back to the root.
    func testNewSessionFromTheCommandPaletteIsAStepOfIt() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot()
        waitForRootTitle()
        app.typeKey("k", modifierFlags: .command)
        let field = element("palette-field")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "⌘K opened no palette")
        field.typeText("new session")
        XCTAssertTrue(element("palette-row-command:new-session").waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(newSessionField().waitForExistence(timeout: 5), "New Session didn't open")
        let crumb = element("palette-breadcrumb")
        XCTAssertTrue(crumb.waitForExistence(timeout: 5), "New Session isn't a step: no breadcrumb")
        crumb.click()
        XCTAssertTrue(newSessionPage().exists, "a click inside the palette closed it")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Esc didn't go back to the palette's root")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-field")
    }

    /// ⌘K in New Session lists its options; each is a step driven by the keys, and a pick shows on the settings chip.
    func testCommandKListsNewSessionsOptionsByKeyboard() async throws {
        try await openPalette()
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(element("palette-action-effort").waitForExistence(timeout: 5), "⌘K listed no Effort option")
        XCTAssertTrue(element("palette-action-project").exists && element("palette-action-workspace").exists)
        app.typeText("effort")
        app.typeKey(.return, modifierFlags: [])
        // The step opens inside the menu (#904), not on the palette.
        let high = element("palette-action-new-session-effort-high")
        XCTAssertTrue(high.waitForExistence(timeout: 5), "the Effort step didn't open in the menu")
        XCTAssertTrue(element("palette-action-menu").exists)
        app.typeText("high")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(newSessionField().waitForExistence(timeout: 5), "the pick didn't go back to New Session")
        expectSettings("Effort High", chip: newSessionChip(), timeout: 5)
    }

    /// The draft is the window's (#866): closing the palette keeps the text, ⌘N reopens it.
    func testTheDraftSurvivesClosingThePalette() async throws {
        try await openPalette()
        let field = newSessionField()
        field.click()
        field.typeText("half a thought")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-new-session")
        openNewSession()
        let kept = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'half a thought'"), object: newSessionField())
        XCTAssertEqual(XCTWaiter().wait(for: [kept], timeout: 5), .completed, "the draft holds \"\(newSessionField().value ?? "")\"")
    }

    func testAPromptOnlySessionStartsAndIsRenamedFromTheOneShot() async throws {
        // The one-shot's answer waits for `releaseNaming()`, so the placeholder can be seen before the rename.
        try installRecordedFakeClaude(gatedNaming: true)
        try await openPalette()
        createSession(prompt: Self.prompt)

        XCTAssertTrue(element("session-row-\(Self.prompt)").waitForExistence(timeout: 20), "the session isn't named from the prompt's excerpt")
        waitForWindowTitle(Self.prompt)
        XCTAssertTrue(promptBubble().waitForExistence(timeout: 20), "the prompt isn't in the transcript")
        XCTAssertTrue(reply().waitForExistence(timeout: 20), "the first turn never ran")

        let asked = XCTNSPredicateExpectation(predicate: NSPredicate { [namingStartedMarker] _, _ in
            FileManager.default.fileExists(atPath: namingStartedMarker.path)
        }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [asked], timeout: 20), .completed, "the daemon never ran the naming one-shot")
        XCTAssertTrue(element("session-row-\(Self.prompt)").exists, "renamed before the one-shot answered")
        releaseNaming()

        XCTAssertTrue(element("session-row-\(Self.generatedTitle)").waitForExistence(timeout: 20), "the one-shot's title never arrived")
        waitUntilGone("session-row-\(Self.prompt)")
        waitForWindowTitle(Self.generatedTitle)
        // The worktree's branch is renamed with it (Project default is a new worktree in a git repo).
        waitForWindowTitle(containing: "· \(Self.generatedBranch)")
    }

    /// workspace ▾ lists the branches: an existing one is checked out; one checked out in the project folder says so and
    /// can't be picked.
    func testTheWorkspaceStepChecksOutAnExistingBranch() async throws {
        try installRecordedFakeClaude()
        try await openPalette(seedBranches: ["feature-x"])
        element("palette-new-session-workspace").click()
        let held = element("palette-row-new-session-workspace-branch-main")
        XCTAssertTrue(held.waitForExistence(timeout: 10), "the project folder's branch isn't listed")
        XCTAssertTrue(held.label.contains("Checked out in the project folder"), "it doesn't say where: \(held.label)")
        held.click()
        XCTAssertTrue(held.exists, "a checked-out branch was picked")
        element("palette-row-new-session-workspace-branch-feature-x").click()
        let workspace = element("palette-new-session-workspace")
        XCTAssertTrue(workspace.waitForExistence(timeout: 5), "the pick didn't go back to New Session")
        XCTAssertEqual(workspace.label, "Branch feature-x")
        createSession(prompt: "checkout")
        // The session is named from the prompt (and renamed by the one-shot); its branch is the person's.
        waitForWindowTitle(containing: "· feature-x")
    }

    /// The composer's toolbar row is the session's own (#866, #1071: inside the bubble): a model picked there is the
    /// agent's at create.
    func testAModelPickedInTheToolbarIsTheNewAgents() async throws {
        try installRecordedFakeClaude()
        try await openPalette()
        XCTAssertFalse(newSessionPage().descendants(matching: .any).matching(identifier: "status-bar").firstMatch.exists)
        pickSetting("status-model", "status-model-opus", chip: newSessionChip())
        createSession(prompt: "with opus")

        let created = try await daemon.poll("the created session", timeout: .seconds(20)) {
            try await self.daemon.sessions().first { $0.name != "main" && $0.agents.first?.settings != nil }
        }
        XCTAssertEqual(created.agents.first?.settings?.model, "opus", "the pick didn't ride the create")
    }

    func testABuiltInCommandIsRefusedInline() async throws {
        try await openPalette()
        submit("/clear now")
        expectError(containing: "only works in a running session")
    }

    func testAPromptThatCannotStartIsKeptInTheComposer() async throws {
        // A claude the daemon resolves (an executable file, so the provider is available and the session is created)
        // that can't be spawned (its interpreter doesn't exist): the first turn can't start.
        let broken = daemon.home.appending(path: "broken-claude")
        try "#!/nonexistent/interpreter\n".write(to: broken, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: broken.path)
        try writeConfig(binary: broken)
        try await openPalette()
        createSession(prompt: Self.prompt)

        XCTAssertTrue(element("session-row-\(Self.prompt)").waitForExistence(timeout: 20), "the session wasn't kept")
        XCTAssertTrue(element("composer-start-error").waitForExistence(timeout: 20), "no start error above the composer")
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let seeded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", Self.prompt), object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [seeded], timeout: 10), .completed, "the composer holds \"\(field.value ?? "")\", not the prompt")

        // The error stays only until the next send (whatever that send's outcome).
        let send = element("composer-send")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: send)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "send never enabled")
        send.click()
        waitUntilGone("composer-start-error")
    }

    /// A claude the daemon can't resolve (`claude.binaryPath` names no file): `session.create` is refused
    /// `providerUnavailable`. The palette closed on commit (#919), so the window says why; no session is added and
    /// the next New Session still holds the prompt.
    func testAnUnavailableProviderRefusesTheSessionAndKeepsThePrompt() async throws {
        try await openPalette { try self.writeConfig(binary: self.daemon.home.appending(path: "no-such-claude")) }
        submit(Self.prompt)
        let refusal = app.sheets.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "isn't available on this Mac")).firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 20), "no refusal in the window")
        XCTAssertFalse(element("session-row-\(Self.prompt)").exists, "a session was added")
        app.sheets.buttons["OK"].click()
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 5))
        openNewSession { self.newSessionButton().click() }
        XCTAssertEqual(newSessionField().value as? String, Self.prompt, "the refused prompt was lost")
    }

    /// The harness's Codex can't run: the menu still lists it (#457), disabled.
    func testAnUnavailableProviderStaysInTheMenuDisabled() async throws {
        try await openPalette()
        openChipMenu(submenu: "palette-new-session-account")
        let rows = menuEntry("palette-new-session-account").menuItems
        // By-index elements go stale while the menu is still opening.
        XCTAssertTrue(rows["composer-add-account"].waitForExistence(timeout: 5), "the provider row opened no submenu")
        let systems = rows.matching(NSPredicate(format: "title == 'System'")).allElementsBoundByIndex
        XCTAssertEqual(systems.count, 2, "one System row per provider")
        XCTAssertEqual(systems.filter(\.isEnabled).count, 1, "the unavailable Codex's System row is pickable")
        closeChipMenu(showing: "palette-new-session-account")
    }

    /// Attachments in New Session (#908): a pasted image is staged under the draft's pending agent before any session exists,
    /// survives the create, and shows on the created session's first prompt.
    func testAPastedImageIsStagedAndShowsOnTheCreatedSessionsFirstPrompt() async throws {
        try installRecordedFakeClaude()
        try await openPalette()
        let field = newSessionField()
        field.click()
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        NSPasteboard.general.clearContents()
        XCTAssertTrue(NSPasteboard.general.setData(png, forType: .png))
        field.typeKey("v", modifierFlags: .command)
        let staged = element("attachment-1")
        XCTAssertTrue(
            waitForValue(staged, "placed", timeout: 20),
            "the pasted image never finished staging: exists \(staged.exists), value \(staged.value ?? "nil"), label \(staged.label), strip \(element("attachment-strip").exists), error shown \(element("palette-new-session-error").exists)")
        field.typeText("describe it")
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-new-session", timeout: 20)
        XCTAssertTrue(promptBubble().waitForExistence(timeout: 20), "↵ didn't create the session")
        let tile = transcript().descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'prompt-attachment-' AND identifier ENDSWITH '-1'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20), "the first prompt shows no image")
    }
}

/// New Session on a host with a second provider (`extraProviders`: Claude-backed "Codex", #222): the provider picker,
/// its effect on the account list and the created agent's provider.
final class NewSessionTwoProvidersUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(extraProviders: ["codex"]) }

    /// The items the provider row's submenu offers right now (it is opened, read and closed again).
    private func choices() -> [String] {
        openChipMenu(submenu: "palette-new-session-account")
        let rows = menuEntry("palette-new-session-account").menuItems
        XCTAssertTrue(rows["composer-add-account"].waitForExistence(timeout: 5), "the provider row opened no submenu")
        let names = rows.allElementsBoundByIndex.map(\.title)
        closeChipMenu(showing: "palette-new-session-account")
        return names
    }

    func testOnePickerGroupsAccountsByProviderAndSetsTheAgentsProviderAndAccount() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try await daemon.createAccount("ClaudeAcct")
        let codexID = try await daemon.createAccount("CodexAcct", provider: "codex")
        launchApp()
        openNewSession { self.newSessionButton().click() }

        expectSettings("Claude", timeout: 10)
        let items = choices()
        for expected in ["System", "ClaudeAcct", "CodexAcct"] {
            XCTAssertTrue(items.contains(expected), "the menu lacks \(expected): \(items)")
        }
        XCTAssertEqual(items.filter { $0 == "System" }.count, 2, "one System row per provider: \(items)")

        pickAccount("CodexAcct")
        expectSettings("Codex · CodexAcct", timeout: 10)

        createSession(prompt: "viacodex")
        XCTAssertTrue(element("session-row-viacodex").waitForExistence(timeout: 20))

        let created = try await daemon.sessions().first { $0.projectID == seed.project.id && $0.name == "viacodex" }
        XCTAssertEqual(created?.agents.first?.resolvedProvider, ProviderID("codex"), "the session's agent isn't Codex's")
        XCTAssertEqual(created?.agents.first?.accountID, codexID, "pinned to the picked account")
    }
}
