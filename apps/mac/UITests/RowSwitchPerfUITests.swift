import PercolatorProtocol
import XCTest

/// Sidebar row switching latency (#626): the app's `session.switch` signpost interval (click to the first frame after the
/// selected session's transcript drew its rows), between two sessions with a conversation each. The functional test
/// always runs; the measurement only with `PERCOLATOR_PERF=1` in the runner (`scripts/perf.sh`, which also turns the load
/// on with `--load`: `PerfLoad`).
final class RowSwitchPerfUITests: PercolatorUITestCase {
    static let sessions = ["first", "second"]
    /// What each session's prompt says: the transcript that shows it is that session's.
    static func prompt(_ session: String) -> String { "perf-\(session)" }

    private var isMeasuring: Bool { ProcessInfo.processInfo.environment["PERCOLATOR_PERF"] == "1" }

    /// Git status on, as in a real daemon: the load's build churn then costs what it costs there.
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(gitStatus: true) }

    /// Each click shows the clicked session's own transcript.
    func testClickingARowShowsThatSessionsTranscript() async throws {
        try await prepare()
        for name in Self.sessions + Self.sessions {
            try switchTo(name)
        }
    }

    /// Ten switches, alternating, each timed by the app's signpost. Opt-in, no baseline.
    func testRowSwitchLatencyMeasurement() async throws {
        try XCTSkipUnless(isMeasuring, "set TEST_RUNNER_PERCOLATOR_PERF=1 (scripts/perf.sh) to measure row switching")
        try await prepare()
        let switchMetric = XCTOSSignpostMetric(
            subsystem: Perf.subsystem, category: Perf.Category.client, name: "\(Perf.Name.sessionSwitch)"
        )
        let options = XCTMeasureOptions()
        options.iterationCount = 10
        var next = 0
        measure(metrics: [switchMetric, XCTClockMetric()], options: options) {
            next += 1
            do { try switchTo(Self.sessions[next % 2]) } catch { XCTFail("\(error)") }
        }
    }

    /// Two worktree sessions with a conversation each (plus, under load, a third running the build), the app showing
    /// the first.
    private func prepare() async throws {
        try installRecordedFakeClaude()
        let names = ["main"] + Self.sessions + (PerfLoad.isRequested ? ["load"] : [])
        let seed = try await daemon.seed(projectName: "demo", sessions: names)
        launchApp()
        for name in Self.sessions {
            let row = element("session-row-\(name)")
            XCTAssertTrue(row.waitForExistence(timeout: 20), "no row for \(name)")
            row.click()
            sendPrompt(Self.prompt(name))
            XCTAssertTrue(
                transcriptText(Self.prompt(name)).waitForExistence(timeout: 20), "\(name)'s prompt never showed in its transcript"
            )
            XCTAssertTrue(transcriptText("Hello from Claude.").waitForExistence(timeout: 20), "\(name)'s turn never finished")
        }
        if PerfLoad.isRequested, let session = seed.sessions.last {
            let load = PerfLoad()
            addTeardownBlock { load.stop() }
            try await load.start(daemon: daemon, in: session)
        }
        try switchTo(Self.sessions[0])
    }

    /// Clicks `name`'s row and waits for its transcript.
    private func switchTo(_ name: String) throws {
        element("session-row-\(name)").click()
        XCTAssertTrue(transcriptText(Self.prompt(name)).waitForExistence(timeout: 20), "switching to \(name) never showed its transcript")
    }

    private func transcriptText(_ text: String) -> XCUIElement {
        app.scrollViews["transcript"].firstMatch.staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }
}
