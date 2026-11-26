import XCTest

/// ⌘F (#871): the palette scoped to the agent finds a message of its transcript and jumps to it.
final class TranscriptSearchUITests: PercolatorUITestCase {
    func testCommandFFindsAMessageAndShowsIt() async throws {
        let (transcript, _, reply) = try await sendHelloAndWait()

        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(element("palette-field").waitForExistence(timeout: 5), "⌘F opened no palette")
        XCTAssertTrue(element("palette-breadcrumb").exists, "the palette isn't scoped to the agent")
        app.typeText("Claude")

        let hit = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'palette-row-transcript:'")).firstMatch
        // The reply is searchable once its turn is written; a keystroke later asks again.
        if !hit.waitForExistence(timeout: 5) {
            app.typeKey(.delete, modifierFlags: [])
            app.typeText("e")
        }
        XCTAssertTrue(hit.waitForExistence(timeout: 10), "no hit for the reply")
        XCTAssertTrue(hit.label.contains("Hello from Claude"), "the row doesn't show the snippet: \(hit.label)")
        app.typeKey(.return, modifierFlags: [])

        waitUntilGone("palette-field")
        XCTAssertTrue(transcript.exists)
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "the reply isn't shown")
    }
}
