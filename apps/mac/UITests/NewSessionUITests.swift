import PercolatorProtocol
import XCTest

/// The prompt-first New Session sheet (#209): a prompt alone starts a session under the prompt's excerpt that the naming
/// one-shot renames, a typed name is kept, an existing branch is checked out, the composer's built-ins are refused and a
/// first prompt that can't start goes back into the composer. The daemon names sessions here (`autoName`); the recorded
/// fake `claude` answers both the turn and the one-shot (`installRecordedFakeClaude`), so no real `claude` ever runs.
/// Text lookups are scoped to the transcript (a whole-app `staticTexts` query is slow).
final class NewSessionUITests: PercolatorUITestCase {
    /// Five words, so its excerpt (the placeholder name) is the prompt itself.
    private static let prompt = "the keychain crash on launch"

    override func makeDaemon() throws -> TestDaemon { try TestDaemon(autoName: true) }

    private func openSheet(seedBranches: [String] = []) async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        for branch in seedBranches { try daemon.seedBranch(branch, in: seed.repo) }
        launchApp()
        newSessionButton().click()
        XCTAssertTrue(element("new-session-prompt").waitForExistence(timeout: 5))
    }

    private func type(_ text: String, into identifier: String) {
        let field = element(identifier)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no \(identifier)")
        field.click()
        field.typeText(text)
    }

    private func create() {
        let create = element("new-session-create")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: create)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "Create never enabled")
        create.click()
        waitUntilGone("new-session-create", timeout: 20)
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

    private func picks(_ item: String, in picker: String) {
        element(picker).click()
        let entry = app.menuItems[item]
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "\(picker) has no \(item)")
        entry.click()
    }

    func testAPromptOnlySessionStartsAndIsRenamedFromTheOneShot() async throws {
        // The one-shot's answer waits for `releaseNaming()`, so the placeholder can be seen before the rename.
        try installRecordedFakeClaude(gatedNaming: true)
        try await openSheet()
        type(Self.prompt, into: "new-session-prompt")
        create()

        XCTAssertTrue(element("session-row-\(Self.prompt)").waitForExistence(timeout: 20), "the session isn't named from the prompt's excerpt")
        waitForWindowTitle(Self.prompt)
        XCTAssertTrue(promptBubble().waitForExistence(timeout: 20), "the prompt isn't in the transcript")
        XCTAssertTrue(
            transcript().staticTexts.matching(NSPredicate(format: "value CONTAINS %@", Self.prompt)).firstMatch.waitForExistence(timeout: 10),
            "the transcript doesn't show the prompt's text")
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

    func testATypedNameIsKept() async throws {
        try installRecordedFakeClaude()
        try await openSheet()
        type(Self.prompt, into: "new-session-prompt")
        type("Keep Mine", into: "new-session-name")
        create()

        XCTAssertTrue(element("session-row-Keep Mine").waitForExistence(timeout: 20))
        XCTAssertTrue(promptBubble().waitForExistence(timeout: 20), "the prompt wasn't sent")
        XCTAssertTrue(reply().waitForExistence(timeout: 20), "the first turn never ended")
        XCTAssertFalse(FileManager.default.fileExists(atPath: namingStartedMarker.path), "a typed name still ran the naming one-shot")
        XCTAssertTrue(element("session-row-Keep Mine").exists, "the typed name was replaced")
        XCTAssertFalse(element("session-row-\(Self.generatedTitle)").exists)
        waitForWindowTitle("Keep Mine")
    }

    func testAnExistingBranchIsCheckedOut() async throws {
        try await openSheet(seedBranches: ["feature-x"])
        type("checkout", into: "new-session-name")
        picks("Existing branch", in: "new-session-workspace-picker")
        XCTAssertTrue(element("new-session-existing-hint").waitForExistence(timeout: 10))
        picks("feature-x", in: "new-session-existing-branch")
        create()

        XCTAssertTrue(element("session-row-checkout").waitForExistence(timeout: 20))
        waitForWindowTitle("checkout")
        waitForWindowTitle(containing: "· feature-x")
    }

    /// The project folder holds `main`: it is listed (saying where), can't be picked, and Create stays disabled.
    func testABranchCheckedOutElsewhereCantBeCreatedFrom() async throws {
        try await openSheet()
        type("checkout", into: "new-session-name")
        picks("Existing branch", in: "new-session-workspace-picker")
        XCTAssertTrue(element("new-session-existing-hint").waitForExistence(timeout: 10))
        let create = element("new-session-create")
        XCTAssertFalse(create.isEnabled, "Create is enabled with no branch to check out")

        element("new-session-existing-branch").click()
        let held = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'main — checked out in'")).firstMatch
        XCTAssertTrue(held.waitForExistence(timeout: 5), "the checked-out branch isn't listed with where it is in use")
        let selectable = held.isEnabled
        if selectable {
            held.click()
        } else {
            // A disabled item can't be chosen: the menu stays open until Esc closes it (the sheet stays).
            app.typeKey(.escape, modifierFlags: [])
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: held)
            XCTAssertEqual(XCTWaiter().wait(for: [closed], timeout: 5), .completed, "the branch menu didn't close")
        }
        XCTAssertTrue(create.waitForExistence(timeout: 5), "the sheet closed")
        XCTAssertFalse(create.isEnabled, "Create is enabled for a branch checked out in the project folder")
        XCTAssertFalse(selectable, "the checked-out branch is listed but not disabled")
    }

    func testABuiltInCommandIsRefusedInTheSheet() async throws {
        try await openSheet()
        type("/clear", into: "new-session-prompt")

        XCTAssertTrue(element("new-session-prompt-error").waitForExistence(timeout: 5), "/clear wasn't refused")
        XCTAssertFalse(element("new-session-create").isEnabled)
    }

    func testAPromptThatCannotStartIsKeptInTheComposer() async throws {
        // A claude the daemon resolves (an executable file, so the provider is available and the session is created)
        // that can't be spawned (its interpreter doesn't exist): the first turn can't start.
        let broken = daemon.home.appending(path: "broken-claude")
        try "#!/nonexistent/interpreter\n".write(to: broken, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: broken.path)
        try writeConfig(binary: broken)
        try await openSheet()
        type(Self.prompt, into: "new-session-prompt")
        create()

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
    /// `providerUnavailable`, the sheet stays open with the error, and no session is added.
    func testAnUnavailableProviderRefusesTheSessionAndKeepsTheSheet() async throws {
        try writeConfig(binary: daemon.home.appending(path: "no-such-claude"))
        try await openSheet()
        type(Self.prompt, into: "new-session-prompt")
        let create = element("new-session-create")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: create)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "Create never enabled")
        create.click()

        let error = element("new-session-error")
        XCTAssertTrue(error.waitForExistence(timeout: 20), "no error in the sheet")
        let text = "isn't available on this Mac"
        let says = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text), object: error)
        XCTAssertEqual(
            XCTWaiter().wait(for: [says], timeout: 5), .completed,
            "the error reads \"\(error.label)\" / \"\(error.value ?? "")\", not the unavailable provider's text")
        XCTAssertTrue(create.exists, "the sheet closed")
        XCTAssertFalse(element("session-row-\(Self.prompt)").exists, "a session was added")
    }

    /// The prompt has the sheet's focus as it opens (typing goes straight into it), and ⌘↩ creates.
    func testThePromptHasFocusAndCommandReturnCreates() async throws {
        try installRecordedFakeClaude()
        try await openSheet()
        let prompt = element("new-session-prompt")
        app.typeText(Self.prompt)
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", Self.prompt), object: prompt)
        XCTAssertEqual(XCTWaiter().wait(for: [typed], timeout: 5), .completed, "the prompt didn't have focus: it holds \"\(prompt.value ?? "")\"")
        XCTAssertEqual(element("new-session-name").value as? String ?? "", "", "typing went into the name")

        app.typeKey(.return, modifierFlags: .command)
        waitUntilGone("new-session-create", timeout: 20)
        XCTAssertTrue(promptBubble().waitForExistence(timeout: 20), "⌘↩ didn't create the session")
        XCTAssertTrue(element("session-row-\(Self.generatedTitle)").waitForExistence(timeout: 20))
    }

    /// The harness's Codex can't run: the picker still lists it (#457), disabled, with a "Set up Codex…" item; the
    /// two-provider cases are `NewSessionTwoProvidersUITests`.
    func testAnUnavailableProviderStaysInThePickerDisabled() async throws {
        try await openSheet()
        XCTAssertTrue(element("new-session-workspace-picker").waitForExistence(timeout: 5))
        let picker = element("new-session-account")
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "the picker dropped the unavailable Codex")
        picker.click()
        let setUp = app.menuItems["Set up Codex…"]
        XCTAssertTrue(setUp.waitForExistence(timeout: 5), "no Set up Codex… item")
        let codexRows = app.menuItems.allElementsBoundByIndex.filter { $0.title == "System" }
        XCTAssertEqual(codexRows.count, 2, "one System row per provider")
        XCTAssertEqual(codexRows.filter(\.isEnabled).count, 1, "the unavailable Codex's System row is pickable")
        app.typeKey(.escape, modifierFlags: [])
    }
}

/// New Session on a host with a second provider (`extraProviders`: Claude-backed "Codex", #222): the provider picker,
/// its effect on the account list and the created agent's provider.
final class NewSessionTwoProvidersUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(extraProviders: ["codex"]) }

    private func waitForValue(of element: XCUIElement, toContain text: String, timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: "value CONTAINS %@ OR title CONTAINS %@", text, text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    /// The items the account picker offers right now (it is opened, read and closed again).
    private func choices() -> [String] {
        let picker = element("new-session-account")
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "no account picker")
        picker.click()
        let names = app.menuItems.allElementsBoundByIndex.map(\.title)
        app.typeKey(.escape, modifierFlags: [])
        return names
    }

    func testOnePickerGroupsAccountsByProviderAndSetsTheAgentsProviderAndAccount() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try await daemon.createAccount("ClaudeAcct")
        let codexID = try await daemon.createAccount("CodexAcct", provider: "codex")
        launchApp()
        newSessionButton().click()

        let picker = element("new-session-account")
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "no account picker with two providers")
        XCTAssertTrue(waitForValue(of: picker, toContain: "Claude"), "the picker isn't on the project default (Claude)")
        let items = choices()
        for expected in ["System", "ClaudeAcct", "CodexAcct"] {
            XCTAssertTrue(items.contains(expected), "the menu lacks \(expected): \(items)")
        }
        XCTAssertEqual(items.filter { $0 == "System" }.count, 2, "one System row per provider: \(items)")

        picker.click()
        let codex = app.menuItems["CodexAcct"]
        XCTAssertTrue(codex.waitForExistence(timeout: 5), "the picker doesn't offer CodexAcct")
        codex.click()
        XCTAssertTrue(waitForValue(of: picker, toContain: "Codex (CodexAcct)"), "the closed picker reads \(picker.value ?? "")")

        let name = element("new-session-name")
        name.click()
        name.typeText("viacodex")
        let create = element("new-session-create")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: create)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "Create never enabled")
        create.click()
        waitUntilGone("new-session-create", timeout: 20)
        XCTAssertTrue(element("session-row-viacodex").waitForExistence(timeout: 20))

        let created = try await daemon.sessions().first { $0.projectID == seed.project.id && $0.name == "viacodex" }
        XCTAssertEqual(created?.agents.first?.resolvedProvider, ProviderID("codex"), "the session's agent isn't Codex's")
        XCTAssertEqual(created?.accountID, codexID, "pinned to the picked account")
    }
}
