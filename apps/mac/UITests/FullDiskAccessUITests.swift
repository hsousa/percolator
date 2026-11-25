import XCTest

/// The Full Disk Access notice in Settings > General (#964), against the app's own daemon: the harness daemon probes a
/// file it owns (`TestDaemon.fullDiskAccessProbe`) instead of the real TCC database, so granting is a chmod and Check
/// Again reads it back. Settings > Remote only points there, and only while remote access is on.
final class FullDiskAccessUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon {
        try TestDaemon(remote: .on, fullDiskAccess: false)
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
    }

    private func openGeneral() {
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        openSettings(tab: "General", pane: "settings-provider-badge")
    }

    func testNoticeShowsInGeneralAndClearsAfterGrant() throws {
        openGeneral()
        XCTAssertTrue(element("general-fda").waitForExistence(timeout: 10), "no Full Disk Access notice")
        XCTAssertTrue(element("general-fda-open").exists)
        let recheck = element("general-fda-recheck")
        XCTAssertTrue(recheck.exists)
        try daemon.setFullDiskAccess(true)
        recheck.click()
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: element("general-fda")
        )
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed, "notice stayed after the grant")
    }

    func testRemotePointsToGeneral() throws {
        openGeneral()
        element("settings-pane-remote-access").click()
        XCTAssertTrue(element("remote-fda").waitForExistence(timeout: 10), "no pointer while remote access is on")
        element("remote-fda-open-general").click()
        XCTAssertTrue(element("general-fda").waitForExistence(timeout: 10), "Fix in General… didn't open General")
    }

    func testNoticeAbsentWhenGranted() throws {
        try daemon.setFullDiskAccess(true)
        openGeneral()
        XCTAssertFalse(element("general-fda").waitForExistence(timeout: 3))
        element("settings-pane-remote-access").click()
        XCTAssertTrue(element("remote-status").waitForExistence(timeout: 10))
        XCTAssertFalse(element("remote-fda").exists)
    }
}
