import XCTest

/// Shared by the suites that drive a fake `claude` reply and the message toolbar under it (#145, #151).
extension PercolatorUITestCase {
    /// The recorded text turn (`Hello from Claude.`), replayed by a fake `claude` so no tokens are spent.
    static let textTurnFixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/text-turn.jsonl")

    /// Writes the fake `claude` (reads the prompt, past the daemon's control requests, prints `turn` — the recorded text turn by default — then idles until
    /// stdin closes) into the daemon's home and points the global config at it. `claude` is global-only: a repo's
    /// `.percolator.json` can't set it. `hostTools` follows the `claude` entry (default `TestDaemon.hostToolsOff`; a suite
    /// with its own fake host tools passes its own fragment, which must keep them off the network and the host's binaries).
    func installFakeClaude(turn: String? = nil, hostTools: String = TestDaemon.hostToolsOff) throws {
        let file = daemon.home.appending(path: "turn.jsonl")
        if let turn {
            try turn.write(to: file, atomically: true, encoding: .utf8)
        } else {
            try FileManager.default.copyItem(at: Self.textTurnFixture, to: file)
        }
        let script = daemon.home.appending(path: "fake-claude")
        try "#!/bin/zsh -f\n\(Self.awaitPrompt)\ncat \(file.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let config = #"{"claude":{"binaryPath":"\#(script.path)"}\#(hostTools)}"#
        try config.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// Sends `hello` and waits for the reply; returns the transcript, the prompt and the reply text elements.
    func sendHelloAndWait(extraArguments: [String] = []) async throws -> (XCUIElement, XCUIElement, XCUIElement) {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp(extraArguments: extraArguments)
        selectHomeAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        let prompt = transcript.staticTexts["hello"].firstMatch
        let reply = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 20))
        XCTAssertTrue(reply.waitForExistence(timeout: 20))
        return (transcript, prompt, reply)
    }

    /// The toolbar strip right under `message` (row ids are daemon-made, so match by position); fails when there is none.
    func toolbar(under message: XCUIElement, in transcript: XCUIElement) throws -> XCUIElement {
        let strips = transcript.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-toolbar-'"))
        XCTAssertTrue(strips.firstMatch.waitForExistence(timeout: 10), "no message toolbar strips in the transcript")
        let below = strips.allElementsBoundByIndex.filter { $0.frame.minY >= message.frame.maxY - 2 }
        return try XCTUnwrap(below.min { $0.frame.minY < $1.frame.minY }, "no toolbar strip under the message")
    }

    func copyButton(in strip: XCUIElement) -> XCUIElement {
        strip.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-action-copy-'")).firstMatch
    }

    /// The sent-time label in a toolbar strip (the row id is daemon-made, so match by prefix).
    func timestamp(in strip: XCUIElement) -> XCUIElement {
        strip.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-time-'")).firstMatch
    }

    /// A hidden (transparent) toolbar's buttons leave the accessibility tree; a shown one's Copy is there and hittable.
    func waitForToolbar(_ strip: XCUIElement, shown: Bool, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: shown ? "exists == true AND hittable == true" : "exists == false")
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: copyButton(in: strip))], timeout: timeout) == .completed
    }

    func waitForValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }
}
