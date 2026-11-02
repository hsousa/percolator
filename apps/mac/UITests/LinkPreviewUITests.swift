import XCTest

/// Click-to-preview on transcript links (#228): a fake `claude` reply links a GitHub issue; the daemon's GitHub provider
/// runs a fake `gh` (`linkPreviews.ghBinaryPath`) that knows one issue and fails for any other, with generic previews off,
/// so nothing reaches the network or the host's real `gh`.
final class LinkPreviewUITests: PercolatorUITestCase {
    /// The issue the fake `gh` knows (`gh api --hostname github.com --method GET repos/acme/widgets/issues/42`: the path is `$6`).
    private static let issueJSON =
        #"{"title":"Widgets explode on resize","number":42,"state":"open","user":{"login":"octo"},"#
        + #""created_at":"2026-10-30T12:00:00Z","body":"Steps…"}"#

    /// Writes the fake `gh` and the fake `claude` whose reply is `reply` (in place of the recorded `Hello from Claude.`,
    /// every occurrence). The link is the reply's first words, so `clickLink`'s coordinate fallback knows where it is.
    private func install(reply: String) throws {
        let gh = daemon.home.appending(path: "fake-gh")
        try """
        #!/bin/zsh -f
        if [[ "$6" == repos/acme/widgets/issues/42 ]]; then
          print -r -- '\(Self.issueJSON)'
        else
          print -u2 -- 'gh: Not Found (HTTP 404)'
          exit 1
        fi

        """.write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
        let turn = try String(contentsOf: Self.textTurnFixture, encoding: .utf8)
            .replacingOccurrences(of: "Hello from Claude.", with: reply)
        // `TestDaemon.hostToolsOff` with the fake `gh` in place of the missing one (generic previews stay off).
        let hostTools = TestDaemon.codexOff + "," + TestDaemon.linkPreviewsConfig(gh: gh.path)
        try installFakeClaude(turn: turn, hostTools: hostTools)
    }

    /// Seeds, launches, sends `hello`; returns the transcript and the reply (matched by `replyText`).
    private func sendHello(replyText: String) async throws -> (XCUIElement, XCUIElement) {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHomeAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        let reply = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", replyText)).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20), "no reply containing \(replyText)")
        return (transcript, reply)
    }

    /// Clicks the link run `title`: as the link element the accessibility tree exposes for a `Text` link run when there is
    /// one, else at its place in the reply (the reply's first words, on its first line).
    private func clickLink(_ title: String, in transcript: XCUIElement, reply: XCUIElement) {
        let link = transcript.links.matching(NSPredicate(format: "label == %@ OR value == %@", title, title)).firstMatch
        if link.waitForExistence(timeout: 3) {
            // A `Text` link run is exposed as a link element but reported not hittable: click its centre instead.
            link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            return
        }
        let line = min(reply.frame.height / 2, 9)
        reply.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 24, dy: line)).click()
    }

    /// The card (a popover: its own window, so queried from the app, not the transcript).
    private var card: XCUIElement { app.descendants(matching: .any)["linkPreview.card"].firstMatch }

    private func text(_ string: String, in container: XCUIElement) -> XCUIElement {
        container.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", string, string)).firstMatch
    }

    private func waitForGone(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter.wait(for: [gone], timeout: timeout) == .completed
    }

    func testClickShowsGitHubCard() async throws {
        try install(reply: "[the widget bug](https://github.com/acme/widgets/issues/42) has the details.")
        let (transcript, reply) = try await sendHello(replyText: "has the details")

        clickLink("the widget bug", in: transcript, reply: reply)
        XCTAssertTrue(card.waitForExistence(timeout: 5), "no preview card after clicking the link")
        XCTAssertTrue(text("Widgets explode on resize", in: card).waitForExistence(timeout: 10), "the card never showed the issue title")
        XCTAssertTrue(text("acme/widgets #42", in: card).exists)

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForGone(card, timeout: 3), "Escape left the card up")

        // Open dismisses the card (under UI tests `AccountLoginFlow.opensInBrowser` keeps the real browser shut).
        clickLink("the widget bug", in: transcript, reply: reply)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        let open = element("linkPreview.open")
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        XCTAssertTrue(waitForGone(card, timeout: 3), "Open left the card up")
    }

    func testUnavailableLinkShowsPlainCard() async throws {
        try install(reply: "[the other bug](https://github.com/acme/widgets/issues/7) has no preview.")
        let (transcript, reply) = try await sendHello(replyText: "has no preview")

        clickLink("the other bug", in: transcript, reply: reply)
        XCTAssertTrue(card.waitForExistence(timeout: 5), "no preview card after clicking the link")
        XCTAssertTrue(text("No preview", in: card).waitForExistence(timeout: 10), "the card never said No preview")
        XCTAssertTrue(text("github.com/acme/widgets/issues/7", in: card).exists)
    }
}
