import XCTest

/// Session switch latency on iOS (#796): the app's `session.switch` signpost interval (row tap to the commit of the frame
/// in which the shown session's transcript first drew its rows, `SessionSwitchProbe`), between two sessions that ran the
/// `.long` turn, at regular width (the list beside the detail, as on an iPad). The functional test always runs; the
/// measurement only with `PERCOLATOR_PERF=1` in the runner and an optimized build without the debug dylib (its
/// signpost names read empty): the command is in `docs/internals/perf.md`. On the worktree's simulator: compare runs on
/// the same simulator and Mac only.
final class SessionSwitchPerfUITests: PercolatorCompanionUITestCase {
    /// `Perf` in PercolatorProtocol (not linked into the UI tests).
    private static let subsystem = "dev.percolator.perf"
    private static let category = "client"
    private static let intervals = ["session.switch", "switch.surface.body", "switch.transcript.make", "switch.transcript.fill"]

    /// The root session (named after the project) and a worktree one.
    private static let sessions = ["demo", "other"]

    private var isMeasuring: Bool { ProcessInfo.processInfo.environment["PERCOLATOR_PERF"] == "1" }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Each tap shows the tapped session's own transcript (its prompt names it, `turnInEverySession`), never the one
    /// the kept collection showed before.
    func testTappingARowShowsThatSessionsTranscript() async throws {
        let app = try await prepare(turn: .text)
        for name in Self.sessions + Self.sessions {
            switchTo(name, in: app)
            let own = transcriptText(app, containing: "Say hello to the phone in \(name)")
            XCTAssertTrue(own.waitForExistence(timeout: 10), "\(name)'s own transcript isn't shown")
            let other = Self.sessions.first { $0 != name }!
            XCTAssertFalse(transcriptText(app, containing: "Say hello to the phone in \(other)").exists, "\(other)'s rows still show")
        }
    }

    /// Ten switches, alternating, each timed by the app's signposts. Opt-in, no baseline.
    func testSessionSwitchLatencyMeasurement() async throws {
        try XCTSkipUnless(isMeasuring, "set TEST_RUNNER_PERCOLATOR_PERF=1 to measure session switching")
        let app = try await prepare()
        let metrics: [XCTMetric] = Self.intervals.map {
            XCTOSSignpostMetric(subsystem: Self.subsystem, category: Self.category, name: $0)
        }
        let options = XCTMeasureOptions()
        options.iterationCount = 10
        var next = 0
        measure(metrics: metrics + [XCTClockMetric()], options: options) {
            next += 1
            switchTo(Self.sessions[next % 2], in: app)
        }
    }

    /// Both sessions ran `turn` (the measurement: the long one); the app shows the first at regular width.
    private func prepare(turn: FixtureSpec.FakeTurn = .long) async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(sessions: Self.sessions, fakeClaudeTurn: turn, turnInEverySession: true))
        let app = launchApp(pairedWith: fixture)
        let toggle = element(app, "debug.sizeClass")
        XCTAssertTrue(toggle.waitForExistence(timeout: 30))
        toggle.tap()
        XCTAssertTrue(element(app, "session-row-\(Self.sessions[0])").waitForExistence(timeout: 30))
        switchTo(Self.sessions[0], in: app)
        return app
    }

    /// Taps the session's row and waits for its detail and a transcript with rows.
    private func switchTo(_ name: String, in app: XCUIApplication) {
        element(app, "session-row-\(name)").tap()
        let detail = app.descendants(matching: .any).matching(identifier: "session.detail")
            .matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 10), "\(name) is not shown")
        let row = app.collectionViews["transcript"].firstMatch.cells.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "\(name)'s transcript drew no rows")
    }

    private func transcriptText(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.collectionViews["transcript"].firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}
