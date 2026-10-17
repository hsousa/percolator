import PercolatorProtocol
import XCTest

final class ReconnectUITests: PercolatorUITestCase {
    @MainActor func testBannerAppearsWhenTheDaemonDiesAndClearsAfterItComesBack() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        XCTAssertFalse(element("connection-banner").exists)

        daemon.kill()
        XCTAssertTrue(element("connection-banner").waitForExistence(timeout: 20))
        XCTAssertTrue(element("session-row-main").exists, "stale state stays visible while reconnecting")

        try await daemon.start() // stands in for launchd's KeepAlive
        XCTAssertTrue(element("connection-banner").waitForNonExistence(timeout: 40))

        // The app resynced and is subscribed again: a session created now appears.
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        _ = try await client.request(
            .sessionCreate(SessionCreateParams(projectID: seed.project.id, name: "after", workspace: .root))
        )
        XCTAssertTrue(element("session-row-after").waitForExistence(timeout: 20))
    }
}
