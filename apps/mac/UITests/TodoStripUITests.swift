import XCTest

final class TodoStripUITests: PercolatorUITestCase {
    /// Expanding the todo strip takes room from the transcript: a transcript scrolled to its end stays at its end.
    func testExpandingTheStripKeepsTheEndOfTheTranscriptInView() async throws {
        try installTodoFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("go")
        element("composer-send").click()

        let marker = app.staticTexts["THE-END-MARKER"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 20))
        let strip = element("todo-strip")
        XCTAssertTrue(strip.waitForExistence(timeout: 10))
        let transcript = element("transcript")

        // Collapse, then expand: the strip grows by its three rows and takes that room from the transcript.
        let expandedTop = strip.frame.minY
        strip.click()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(strip.value as? String, "collapsed")
        XCTAssertGreaterThan(strip.frame.minY, expandedTop, "collapsing the strip gives its room back")
        strip.click()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(strip.value as? String, "expanded")
        XCTAssertEqual(strip.frame.minY, expandedTop, accuracy: 1)
        XCTAssertTrue(marker.exists)
        XCTAssertLessThanOrEqual(marker.frame.maxY, strip.frame.minY + 1, "the end of the answer slid under the strip")
        XCTAssertGreaterThanOrEqual(marker.frame.minY, transcript.frame.minY)
    }
}
