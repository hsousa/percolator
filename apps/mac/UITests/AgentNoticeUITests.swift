import XCTest

/// A provider's informational line (Claude `system/informational`) shows as a quiet notice row, not the "Unrecognized
/// output" raw-JSON tile (#246).
final class AgentNoticeUITests: PercolatorUITestCase {
    static let noticeText = "Claude can't use thinking from another organization"

    /// The recorded text turn with a `system/informational` warning line right after its init line.
    private func turnWithNotice() throws -> String {
        var lines = try String(contentsOf: Self.textTurnFixture, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let notice = #"{"type":"system","subtype":"informational","level":"warning","content":"\#(Self.noticeText)","uuid":"notice-1","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be"}"#
        lines.insert(notice, at: 1)
        return lines.joined(separator: "\n") + "\n"
    }

    func testAnInformationalLineShowsAsANoticeRow() async throws {
        try installFakeClaude(turn: turnWithNotice())
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()

        let transcript = app.scrollViews["transcript"].firstMatch
        let reply = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20))
        let notice = transcript.descendants(matching: .any)["agent-notice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        // A static-text element exposes its accessibility label as its value on macOS.
        let spoken = notice.value as? String ?? ""
        XCTAssertTrue(spoken.hasPrefix("Warning:"), "value: \(spoken)")
        XCTAssertTrue(spoken.contains(Self.noticeText), "value: \(spoken)")
        XCTAssertFalse(transcript.staticTexts["Unrecognized output"].exists)
    }
}
