import XCTest

/// A region's tab bar scrolls the selected tab into view (#921), as a browser's does.
final class TabBarScrollUITests: PercolatorUITestCase {
    /// Terminals open in the bottom region: enough of them overflow its tab bar. Each new tab is selected, so the tab bar
    /// follows it: the newest tab is hittable, the first one has scrolled out.
    func testANewTabPastTheStripsEdgeScrollsIntoView() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        let tabs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-terminal:"))
        let count = 16
        for opened in 1...count {
            addTab("terminal")
            XCTAssertTrue(
                NSPredicate(format: "count == %d", opened).evaluate(with: tabs) || tabs.element(boundBy: opened - 1).waitForExistence(timeout: 30),
                "terminal tab \(opened) opened"
            )
        }

        let newest = tabs.element(boundBy: count - 1)
        let hittable = NSPredicate(format: "isHittable == true")
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: newest)], timeout: 10), .completed,
            "the newest tab scrolled into view"
        )
        XCTAssertFalse(tabs.element(boundBy: 0).isHittable, "the tab bar overflowed: the first tab is scrolled out")
    }
}
