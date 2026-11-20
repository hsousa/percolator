import PercolatorProtocol
import XCTest

/// The project Settings' Disk section (#805): nothing measured until opened, then the scan's rows; Reclaim… lists the
/// dry run with the automatic set checked and free worktrees unchecked, and reclaims what the person checks.
final class DiskSettingsUITests: PercolatorUITestCase {
    private func expectText(_ id: String, contains text: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        let shown = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let wait = XCTNSPredicateExpectation(predicate: shown, object: element(id))
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: timeout), .completed, "\(id) never showed \(text)", file: file, line: line)
    }

    /// Turns the daemon's low-space reclaim off (`disk.lowSpace: 0`, read at each check): on a VM disk below the default
    /// threshold it trashes free worktrees right after an archive.
    private func lowSpaceOff() throws {
        let url = daemon.home.appending(path: "config.json")
        var config = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        config["disk"] = ["lowSpace": 0]
        try JSONSerialization.data(withJSONObject: config).write(to: url, options: .atomic)
    }

    func testOpeningTheSectionScansAndReclaimTrashesAFreeWorktree() async throws {
        try lowSpaceOff()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "done"])
        try await daemon.withConnection { client, _ in
            _ = try await client.request(.sessionArchive(SessionArchiveParams(sessionID: seed.sessions[1].id, removeWorktree: false, force: false)))
        }
        // The archive answers before its worktree is back in the pool: scan only once it is free.
        _ = try await daemon.poll("the archived worktree freed", timeout: .seconds(20)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.projects.first { $0.id == seed.project.id }?.worktreePool?.free == 1 ? true : nil
            }
        }
        launchApp()
        openProjectSettings()

        let show = element("settings-disk-show")
        XCTAssertTrue(show.waitForExistence(timeout: 10), "no Disk section")
        XCTAssertFalse(element("settings-disk-volume").exists, "measured before the section was opened")
        show.click()
        expectText("settings-disk-free", contains: "1 free worktree")
        XCTAssertTrue(element("settings-disk-volume").exists, "no volume row")
        XCTAssertTrue(element("settings-disk-checkout").exists, "no checkout row")

        element("settings-disk-reclaim").click()
        let sheet = element("disk-reclaim")
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "no Reclaim sheet")
        let freeSlot = element("disk-reclaim-item-freeSlot-0")
        XCTAssertTrue(freeSlot.waitForExistence(timeout: 20), "the free worktree isn't offered")
        XCTAssertEqual(freeSlot.value as? Int, 0, "a free worktree is checked by default")
        freeSlot.click()
        let confirm = element("disk-reclaim-confirm")
        XCTAssertTrue(confirm.isEnabled, "Reclaim stays disabled with an item checked")
        confirm.click()
        XCTAssertTrue(element("disk-reclaim-done").waitForExistence(timeout: 20), "the reclaim never finished")
        _ = try await daemon.poll("the free worktree trashed", timeout: .seconds(20)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.projects.first { $0.id == seed.project.id }?.worktreePool?.free == 0 ? true : nil
            }
        }
        element("disk-reclaim-close").click()
        // The section measures again after a reclaim.
        expectText("settings-disk-free", contains: "No free worktrees")
    }
}
