import XCTest

/// Fork from Here (#147, #917): the last reply's Fork opens the palette's Fork Session step, Same workspace forks, the new
/// session is selected and shows the conversation, and its first prompt resumes the forked conversation; Esc closes it.
final class ForkSessionUITests: PercolatorUITestCase {
    private func send(_ text: String) {
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(text)
        element("composer-send").click()
    }

    private func reply(_ text: String) -> XCUIElement {
        replies(text).firstMatch
    }

    /// Every text element showing `text` in the transcript (a rendered reply can expose more than one).
    private func replies(_ text: String) -> XCUIElementQuery {
        app.scrollViews["transcript"].firstMatch.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", text))
    }

    /// A Workspace option, by its title: a segmented `Picker`'s segments have no id on the Mac (#1737).
    private func workspace(_ title: String) -> XCUIElement {
        app.radioButtons[title].firstMatch
    }

    private func isPicked(_ option: XCUIElement) -> Bool {
        option.isSelected || option.value as? Int == 1
    }

    /// Seeds `demo`, sends one prompt to its home agent (the resume fake writes Claude's transcript under the test's own
    /// config dir, so the daemon can fork it), then opens the fork step from the reply's Fork.
    /// Returns how many text elements show the reply in the source transcript, so the fork can be held to the same count.
    @discardableResult
    private func openForkStep(seedBranches: [String] = []) async throws -> Int {
        try installResumeFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        for branch in seedBranches { try daemon.seedBranch(branch, in: seed.repo) }
        launchApp()
        selectRootAgent(timeout: 20)
        send("first")
        let transcript = app.scrollViews["transcript"].firstMatch
        let first = reply("First turn.")
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        let sourceCount = replies("First turn.").count

        let strip = try toolbar(under: first, in: transcript)
        first.hover()
        XCTAssertTrue(waitForToolbar(strip, shown: true), "the reply's toolbar didn't show on hover")
        let fork = strip.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-action-fork-'")).firstMatch
        XCTAssertTrue(fork.waitForExistence(timeout: 10), "no Fork action on the last reply")
        fork.click()
        XCTAssertTrue(element("palette-form-field-name").waitForExistence(timeout: 10))
        return sourceCount
    }

    func testForkingTheLastReplyOpensANewSessionWithTheConversation() async throws {
        let sourceCount = try await openForkStep()
        XCTAssertGreaterThan(sourceCount, 0)
        XCTAssertEqual(element("palette-form-field-name").value as? String, "demo fork")
        XCTAssertTrue(isPicked(workspace("Same workspace")), "the form doesn't show where the fork goes")
        XCTAssertFalse(isPicked(workspace("New worktree")))
        workspace("Same workspace").click()
        element("palette-form-submit").click()

        XCTAssertTrue(element("palette-form-field-name").waitForNonExistence(timeout: 20), "the palette stayed: \(element("palette-form-error").label)")
        waitForWindowTitle("demo fork", timeout: 20)
        XCTAssertTrue(reply("First turn.").waitForExistence(timeout: 20), "the fork doesn't show the conversation")
        let sessions = try await daemon.sessions()
        let forks = sessions.filter { $0.name == "demo fork" }
        XCTAssertEqual(forks.count, 1)
        let forkID = try XCTUnwrap(forks.first?.agents.first?.conversationID, "the fork has no conversation id")
        // The fork shows the reply exactly as the source did: once, not doubled by a replay or a stale transcript.
        XCTAssertEqual(
            replies("First turn.").count, sourceCount,
            "the fork's transcript shows the first reply a different number of times than the source"
        )

        send("again")
        XCTAssertTrue(reply("Resumed turn.").waitForExistence(timeout: 20), "the fork's first prompt didn't resume")
        // The fork's own conversation, never the source's.
        XCTAssertTrue(
            resumeFakeClaudeLaunches().last?.contains("--resume \(forkID)") == true,
            "launches: \(resumeFakeClaudeLaunches()), fork id \(forkID)"
        )
    }

    func testEscapeClosesTheStepWithoutForking() async throws {
        try await openForkStep()
        element("palette-form-field-name").typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("palette-form-field-name").waitForNonExistence(timeout: 10))
        waitForWindowTitle("demo", timeout: 10)
        let sessions = try await daemon.sessions()
        XCTAssertTrue(sessions.allSatisfy { $0.name != "demo fork" })
    }

    func testForkingIntoANewWorktreeCreatesItsBranch() async throws {
        let sourceCount = try await openForkStep()
        workspace("New worktree").click()
        let branch = element("palette-form-field-branch")
        XCTAssertTrue(branch.waitForExistence(timeout: 10))
        XCTAssertTrue(isPicked(workspace("New worktree")), "New worktree isn't shown as picked")
        XCTAssertFalse(isPicked(workspace("Same workspace")))
        branch.click()
        branch.typeText("forked-branch")
        element("palette-form-submit").click()

        XCTAssertTrue(element("palette-form-field-name").waitForNonExistence(timeout: 20), "the palette stayed: \(element("palette-form-error").label)")
        waitForWindowTitle("demo fork", timeout: 20)
        XCTAssertTrue(reply("First turn.").waitForExistence(timeout: 20), "the fork doesn't show the conversation")
        XCTAssertEqual(replies("First turn.").count, sourceCount, "the fork shows the first reply a different number of times than the source")
        let sessions = try await daemon.sessions()
        let fork = try XCTUnwrap(sessions.first { $0.name == "demo fork" }, "no fork session")
        guard case let .worktree(_, forkBranch, _, _) = fork.workspace else { return XCTFail("the fork isn't a worktree: \(fork.workspace)") }
        XCTAssertEqual(forkBranch, "forked-branch")
        let source = try XCTUnwrap(sessions.first { $0.name == "demo" || $0.id != fork.id }, "no source session")
        XCTAssertNotEqual(source.id, fork.id)
        XCTAssertEqual(sessions.filter { $0.name == "demo fork" }.count, 1)
    }

    func testAnExistingBranchShowsInlineAndKeepsTheStep() async throws {
        try await openForkStep(seedBranches: ["taken"])
        workspace("New worktree").click()
        let branch = element("palette-form-field-branch")
        XCTAssertTrue(branch.waitForExistence(timeout: 10))
        branch.click()
        branch.typeText("taken")
        let inline = element("palette-form-problem-branch")
        XCTAssertTrue(inline.waitForExistence(timeout: 10), "no inline error for an existing branch")
        element("palette-form-submit").click()
        XCTAssertTrue(element("palette-form-field-name").exists)
        let sessions = try await daemon.sessions()
        XCTAssertTrue(sessions.allSatisfy { $0.name != "demo fork" })
    }
}
