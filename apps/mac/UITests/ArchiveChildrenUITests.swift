import Foundation
import PercolatorClient
import PercolatorProtocol
import XCTest

/// Archiving a parent with an unfinished child (#1269): the window asks Keep Running / Archive Them / Cancel, and a
/// child that would lose work asks again, destructively, before its changes are discarded.
final class ArchiveChildrenUITests: PercolatorUITestCase {
    /// The root session carries the project's name (`TestDaemon.seed`).
    private func childRow() -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND identifier != %@", "session-row-", "session-row-demo")
        ).firstMatch
    }

    private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    /// The seeded root session `demo` with a child the agent spawned in a new worktree, approved through the card.
    private func spawnChild() async throws -> (parent: Session, child: Session) {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        let (client, _) = try await daemon.connect()
        try await client.prompt("hello", to: seed.root.agents[0].id)
        addTeardownBlock { await client.close() }
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        addTeardownBlock { await tool.close() }
        let spawn = Request.sessionSpawn(SessionSpawnParams(sessionID: seed.root.id, prompt: "fix the flaky test"))
        let answer = Task.detached { try await tool.send(spawn) }
        let once = app.buttons["spawn-approval-allow"]
        XCTAssertTrue(once.waitForExistence(timeout: 15), "the approval card never appeared")
        let armed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: once)
        XCTAssertEqual(XCTWaiter().wait(for: [armed], timeout: 15), .completed, "the buttons never armed")
        once.click()
        // Under the `ask` policy the spawn answers `spawnPending` and the Allow starts the child: read it back.
        _ = try await answer.value
        let child = try await daemon.poll("the spawned child", timeout: .seconds(15)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.sessions.first { $0.parentID == seed.root.id && $0.status != .creating }
            }
        }
        XCTAssertTrue(childRow().waitForExistence(timeout: 15), "the child row never appeared")
        return (seed.root, child)
    }

    /// Waits until `done`, answering the parent's own running-work question if it comes in between: its agent is told
    /// its child started (a turn), which may still run (the accumulated answers are pinned by `ArchiveChildrenSceneTests`).
    private func answeringRunningWork(timeout: TimeInterval = 15, until done: () -> Bool) -> Bool {
        let running = button("archive-running-confirm")
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if done() { return true }
            if running.waitForExistence(timeout: 0.5) { running.click() }
        }
        return done()
    }

    private var parentRow: XCUIElement { app.descendants(matching: .any)["session-row-demo"].firstMatch }

    private func status(of session: Session) async throws -> SessionStatus? {
        try await daemon.withConnection { _, welcome in welcome.snapshot.sessions.first { $0.id == session.id }?.status }
    }

    private func expectArchived(_ session: Session) async throws {
        _ = try await daemon.poll("\(session.name) archived", timeout: .seconds(15)) {
            try await self.status(of: session) == .archived ? true : nil
        }
    }

    private func archiveParent() {
        XCTAssertTrue(parentRow.waitForExistence(timeout: 15))
        parentRow.rightClick()
        let item = app.menuItems["Archive"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the row's menu has no Archive")
        item.click()
    }

    /// Cancel archives nothing; Keep Running archives the parent alone, its child keeps running on its own.
    func testKeepRunningArchivesTheParentAlone() async throws {
        let (parent, child) = try await spawnChild()
        archiveParent()
        let cancel = button("archive-children-cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), "archiving a parent with an unfinished child asked nothing")
        XCTAssertTrue(button("archive-children-archive").exists, "the alert offers no Archive Them")
        cancel.click()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
        let parentStatus = try await status(of: parent)
        XCTAssertNotEqual(parentStatus, .archived, "Cancel archived the parent")

        archiveParent()
        let keep = button("archive-children-keep")
        XCTAssertTrue(keep.waitForExistence(timeout: 15))
        keep.click()
        XCTAssertTrue(answeringRunningWork { !parentRow.exists }, "Keep Running didn't archive the parent")
        try await expectArchived(parent)
        XCTAssertTrue(childRow().waitForExistence(timeout: 10), "the kept child left the sidebar")
        let childStatus = try await status(of: child)
        XCTAssertNotEqual(childStatus, .archived, "Keep Running archived the child")
    }

    /// Archive Them on a child with uncommitted changes asks again, naming the loss; Discard and Archive archives both.
    func testArchiveThemAsksAgainBeforeDiscardingTheChildsChanges() async throws {
        let (parent, child) = try await spawnChild()
        guard case .worktree(let path, _, _, _) = child.workspace else {
            XCTFail("the child has no worktree: \(child.workspace)")
            return
        }
        let readme = URL(fileURLWithPath: path).appending(path: "README.md")
        _ = try await daemon.poll("the child's checkout", timeout: .seconds(15)) {
            FileManager.default.fileExists(atPath: readme.path) ? true : nil
        }
        try "# changed\n".write(to: readme, atomically: true, encoding: .utf8)

        archiveParent()
        let archiveThem = button("archive-children-archive")
        XCTAssertTrue(archiveThem.waitForExistence(timeout: 15), "archiving a parent with an unfinished child asked nothing")
        archiveThem.click()
        let discard = button("archive-children-discard")
        XCTAssertTrue(answeringRunningWork { discard.exists }, "a child losing its changes wasn't asked about")
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "uncommitted changes")).firstMatch.exists,
            "the second alert doesn't name the loss"
        )
        let childStatus = try await status(of: child)
        XCTAssertNotEqual(childStatus, .archived, "the child was archived before the second answer")
        discard.click()
        try await expectArchived(parent)
        try await expectArchived(child)
        XCTAssertTrue(childRow().waitForNonExistence(timeout: 10), "the archived child stayed in the sidebar")
    }
}
