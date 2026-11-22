import PercolatorClient
import PercolatorProtocol
import Synchronization
import XCTest

/// Person approvals (#492, ADR 0005) against a second harness daemon the app adds as a remote host: a paired device is
/// the person, so the app gets that daemon's `person.approval`. The daemon runs the person-only gate without a
/// rendezvous (`TestDaemon.startWithPersonGate`); the asker is a plain local client of it (never the person) setting a host
/// setting (every `host.setSetting` is person-only).
final class PersonApprovalUITests: PercolatorUITestCase {
    nonisolated private static let hostName = "Studio"
    private var remote: TestDaemon!

    /// What the asker's request ended with.
    enum Outcome: Equatable, Sendable {
        case accepted
        case failed(ProtocolError.Code)
        case other(String)
    }

    /// The asker's outcome once its request ends (nil while it waits for the person).
    final class Asker: Sendable {
        let client: DaemonClient
        private let result = Mutex<Outcome?>(nil)
        private let seen = Mutex<[String]>([])
        /// Events this connection got (it hears its own approval too): tells a daemon-side failure from the app's.
        var events: [String] { seen.withLock { $0 } }
        func saw(_ event: String) { seen.withLock { $0.append(event) } }
        init(client: DaemonClient) { self.client = client }
        var outcome: Outcome? { result.withLock { $0 } }
        func finish(_ outcome: Outcome) { result.withLock { $0 = outcome } }
    }

    /// Pairs the app with `remote` (the gate off: pairing approval is itself person-only), then restarts `remote` with
    /// the gate on and waits for the app to be connected to it again.
    private func startPaired() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        remote = try await startRemoteDaemon()
        _ = try await remote.seed(projectName: "remote", sessions: ["remote-main"])
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))

        app.menuBars.menuBarItems["File"].click()
        let item = app.menuItems["Add Host…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
        let nameField = element("add-host-name")
        XCTAssertTrue(nameField.waitForExistence(timeout: 10))
        nameField.click()
        nameField.typeText(Self.hostName)
        let urlField = element("add-host-url")
        urlField.click()
        urlField.typeText(remote.remoteURL.absoluteString)
        element("add-host-connect").click()
        XCTAssertTrue(element("add-host-code").waitForExistence(timeout: 20), "the sheet never showed a pairing code")
        try await remote.approveNextPairing()
        XCTAssertTrue(element("add-host-code").waitForNonExistence(timeout: 20), "the sheet didn't close once paired")
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))

        remote.kill()
        // The app noticed: it shows the host's state instead of its (stale) sessions.
        XCTAssertTrue(element("host-state").waitForExistence(timeout: 20), "the app never saw the host go")
        try await remote.startWithPersonGate()
        try await remote.waitUntilListening()
        XCTAssertTrue(element("host-state").waitForNonExistence(timeout: 30), "the app never reconnected to the host")
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))
        // The sheet goes to the ACTIVE window only (else a notification): make sure the app is in front again (the
        // runner can take focus while the harness restarts the daemon).
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the app did not come to the foreground")
    }

    /// Connects to `remote` as a plain local client and asks for a person-only change in the background.
    private func ask() async throws -> Asker {
        let (client, _) = try await remote.connect()
        addTeardownBlock { await client.close() }
        let asker = Asker(client: client)
        // Detached: the test holds the main actor in synchronous XCUI waits, which would starve a main-actor task.
        Task.detached {
            for await event in client.events { asker.saw(String(describing: event.event).prefix(80).description) }
        }
        Task.detached {
            do {
                switch try await client.request(.hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(true)))) {
                case .accepted: asker.finish(.accepted)
                case .failure(let error): asker.finish(.failed(error.code))
                default: asker.finish(.other("unexpected response"))
                }
            } catch let error as ProtocolError {
                asker.finish(.failed(error.code))
            } catch {
                asker.finish(.other("\(error)"))
            }
        }
        return asker
    }

    private func awaitOutcome(_ asker: Asker) async throws -> Outcome {
        try await remote.poll("the asker's answer", timeout: .seconds(20)) { asker.outcome }
    }

    private func awaitArmedSheet(_ asker: Asker) -> Bool {
        guard element("person-approval-sheet").waitForExistence(timeout: 30) else {
            let tree = app.debugDescription.split(separator: "\n").prefix(80).joined(separator: "\n")
            XCTFail("no person approval sheet; asker: \(asker.outcome.map { "\($0)" } ?? "still waiting"), events \(asker.events); app:\n\(tree)")
            return false
        }
        XCTAssertTrue(element("person-approval-summary").exists)
        XCTAssertTrue(element("person-approval-host").exists, "a remote host's request names the host")
        XCTAssertTrue(element("person-approval-origin").exists)
        let allow = element("person-approval-allow")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: allow)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "the buttons never armed")
        return true
    }

    func testAllowOnceLetsTheRequestThroughAndDismissesTheSheet() async throws {
        try await startPaired()
        let asker = try await ask()
        guard awaitArmedSheet(asker) else { return }
        element("person-approval-allow").click()
        XCTAssertTrue(element("person-approval-sheet").waitForNonExistence(timeout: 10))
        let outcome = try await awaitOutcome(asker)
        XCTAssertEqual(outcome, .accepted)
    }

    func testDenyRefusesTheRequest() async throws {
        try await startPaired()
        let asker = try await ask()
        guard awaitArmedSheet(asker) else { return }
        element("person-approval-deny").click()
        XCTAssertTrue(element("person-approval-sheet").waitForNonExistence(timeout: 10))
        let outcome = try await awaitOutcome(asker)
        XCTAssertEqual(outcome, .failed(.personDenied))
    }

    func testTheSheetGoesWhenTheAskerLeaves() async throws {
        try await startPaired()
        let asker = try await ask()
        guard awaitArmedSheet(asker) else { return }
        await asker.client.close()
        XCTAssertTrue(element("person-approval-sheet").waitForNonExistence(timeout: 20), "the resolved request's sheet stayed")
    }
}
