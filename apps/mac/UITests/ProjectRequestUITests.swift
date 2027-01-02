import PercolatorClient
import PercolatorProtocol
import XCTest

/// Projects an agent asks for (#1732, ADR 0078): its `.tool` connection asks, the call answers at once, and the card in its
/// chat waits for the person. Clones come from local repositories (`TestDaemon.serveClones`), never the network.
final class ProjectRequestUITests: PercolatorUITestCase {
    private func waitFor(_ id: String, reading text: String, timeout: TimeInterval = 15) {
        let element = element(id)
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout)
        XCTAssertEqual(result, .completed, "\(id) doesn't read \(text): \(element.exists ? element.debugDescription : "missing")")
    }

    private func waitUntilEnabled(_ id: String) {
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: element(id))
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 15), .completed, "\(id) never armed")
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The app on a session whose agent runs, and that agent's own connection.
    private func start() async throws -> (tool: ToolConnectionHelper, session: SessionID) {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        let (client, _) = try await daemon.connect()
        try await client.prompt("hello", to: seed.root.agents[0].id)
        addTeardownBlock { await client.close() }
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        addTeardownBlock { await tool.close() }
        return (tool, seed.root.id)
    }

    private func ask(_ params: ProjectRequestParams, _ tool: ToolConnectionHelper) async throws {
        guard case .projectRequested(let requested) = try await tool.send(.sessionRequestProject(params)) else {
            return XCTFail("the request wasn't taken")
        }
        XCTAssertNotNil(requested.requestID)
        XCTAssertTrue(element("project-request").waitForExistence(timeout: 15), "the card never appeared")
    }

    /// The picker opens over the chat and comes back with its location; only Allow clones.
    func testACloneGoesWhereThePickerSaid() async throws {
        try daemon.makeRepository(named: "other")
        try daemon.serveClones(["https://git.test/acme/": "file://\(daemon.home.path)/repos/"])
        let (tool, session) = try await start()
        try await ask(ProjectRequestParams(
            sessionID: session, kind: .clone, url: "https://git.test/acme/other", reason: "The fix belongs there."), tool)
        waitFor("project-request-reason", reading: "As described by the agent: The fix belongs there.")
        waitFor("project-request-repository", reading: "acme/other")
        waitFor("project-request-destination", reading: "already exists")
        XCTAssertFalse(element("project-request-allow").isEnabled, "Allow is offered over a folder that isn't empty")

        element("project-request-location").click()
        let path = element("location-picker-path")
        XCTAssertTrue(path.waitForExistence(timeout: 10), "the location picker didn't open over the chat")
        element("location-picker-cancel").click()
        waitUntilGone("location-picker-path")
        waitFor("project-request-destination", reading: "already exists")

        element("project-request-location").click()
        XCTAssertTrue(path.waitForExistence(timeout: 10))
        path.click()
        app.typeKey("a", modifierFlags: .command)
        path.typeText(daemon.home.path + "/clones")
        waitFor("location-picker-status", reading: "will be created")
        capture("project-request-picker")
        element("location-picker-choose").click()
        waitUntilGone("location-picker-path")
        waitFor("project-request-destination", reading: "clones/other will be created")
        XCTAssertFalse(FileManager.default.fileExists(atPath: daemon.home.appending(path: "clones/other").path), "choosing a location cloned")
        capture("project-request-clone")
        waitUntilEnabled("project-request-allow")
        element("project-request-allow").click()
        waitUntilGone("project-request")
        XCTAssertTrue(element("project-header-Other").waitForExistence(timeout: 20), "the cloned project isn't in the sidebar")
        XCTAssertTrue(FileManager.default.fileExists(atPath: daemon.home.appending(path: "clones/other/README.md").path))
    }

    /// The name typed on the card is the project's; Deny adds nothing.
    func testANewProjectTakesTheNameTypedAndDenyAddsNothing() async throws {
        try daemon.setGitIdentity()
        let (tool, session) = try await start()
        try await ask(ProjectRequestParams(sessionID: session, kind: .create, name: "moon", reason: "A place for it."), tool)
        let name = element("project-request-name")
        name.click()
        app.typeKey("a", modifierFlags: .command)
        name.typeText("moon-garden")
        waitFor("project-request-destination", reading: "moon-garden will be created")
        capture("project-request-new")
        waitUntilEnabled("project-request-allow")
        element("project-request-allow").click()
        waitUntilGone("project-request")
        XCTAssertTrue(element("project-header-moon-garden").waitForExistence(timeout: 20), "the new project isn't in the sidebar")

        let folder = try daemon.makeRepository(named: "second")
        try await ask(ProjectRequestParams(sessionID: session, kind: .folder, path: folder.path, reason: "It is used here."), tool)
        waitFor("project-request-folder", reading: "repos/second")
        capture("project-request-folder")
        waitUntilEnabled("project-request-deny")
        element("project-request-deny").click()
        waitUntilGone("project-request")
        XCTAssertFalse(element("project-header-Second").exists || element("project-header-second").exists, "a denied folder was added")
    }
}
