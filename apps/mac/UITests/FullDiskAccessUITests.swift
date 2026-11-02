import XCTest

/// The Full Disk Access notice in Settings > Devices, against the app's own daemon: the harness daemon probes a file
/// it owns (`TestDaemon.fullDiskAccessProbe`) instead of the real TCC database, so granting is a chmod and Check Again
/// reads it back.
final class FullDiskAccessUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon {
        try TestDaemon(fullDiskAccess: false)
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
    }

    private func openDevices() {
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        openSettings(tab: "Devices", pane: "devices-pane")
    }

    func testNoticeShowsAndClearsAfterGrant() throws {
        openDevices()
        XCTAssertTrue(element("remote-fda").waitForExistence(timeout: 10), "no Full Disk Access notice")
        XCTAssertTrue(element("remote-fda-open").exists)
        let recheck = element("remote-fda-recheck")
        XCTAssertTrue(recheck.exists)
        try daemon.setFullDiskAccess(true)
        recheck.click()
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: element("remote-fda")
        )
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed, "notice stayed after the grant")
    }

    func testNoticeAbsentWhenGranted() throws {
        try daemon.setFullDiskAccess(true)
        openDevices()
        XCTAssertTrue(element("remote-status").waitForExistence(timeout: 10))
        XCTAssertFalse(element("remote-fda").exists)
    }
}
