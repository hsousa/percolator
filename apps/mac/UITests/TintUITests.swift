import PercolatorProtocol
import XCTest

final class TintUITests: PercolatorUITestCase {
    func testChoosingAPresetTintsTheProjectAndResetBringsBackTheDefault() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        let header = element("project-header-demo")
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        XCTAssertEqual(header.value as? String, "default")

        header.rightClick()
        element("project-menu-edit").click()
        XCTAssertTrue(element("project-editor").waitForExistence(timeout: 10))
        element("color-#1C7ED6").click()

        let tinted = NSPredicate(format: "value == '#1C7ED6'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: tinted, object: header)], timeout: 10), .completed)
        // The daemon holds it, so another client sees it too.
        let (client, welcome) = try await daemon.connect()
        await client.close()
        XCTAssertEqual(welcome.snapshot.projects.first?.settings?.effectiveTint, "#1C7ED6")

        element("color-default").click()
        let reset = NSPredicate(format: "value == 'default'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: reset, object: header)], timeout: 10), .completed)
    }
}
