import PercolatorProtocol
import XCTest

/// Sidebar row switching latency (#626): the app's `session.switch` signpost interval (click to the first frame after the
/// selected session's transcript drew its rows), between two sessions with a conversation each: a one-turn one, or
/// (#743) `LargeTranscript` loaded the way a daemon restart loads it. The functional tests always run; the measurements
/// only with `PERCOLATOR_PERF=1` in the runner (`scripts/perf.sh`, which also turns the load on with `--load`:
/// `PerfLoad`). The large one also measures the click-to-phase intervals (`docs/internals/perf.md`).
final class RowSwitchPerfUITests: PercolatorUITestCase {
    static let sessions = ["first", "second"]
    /// What each session's prompt says: the transcript that shows it is that session's.
    static func prompt(_ session: String) -> String { "perf-\(session)" }

    /// Each session's agent tab id, by name: what tells two sessions holding the same conversation apart.
    private var agentTabs: [String: String] = [:]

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

    /// The same with a large transcript in each session (#743).
    func testClickingARowShowsThatSessionsLargeTranscript() async throws {
        try await prepare(large: true)
        for name in Self.sessions + Self.sessions {
            try switchTo(name)
            try expectShowing(name)
            let marker = transcriptText(LargeTranscript.lastMarker)
            XCTAssertTrue(marker.exists, "\(name)'s large conversation is not in its transcript")
            XCTAssertLessThanOrEqual(
                marker.frame.maxY, transcriptText(Self.prompt(name)).frame.minY, "\(name)'s large conversation is not above its prompt"
            )
        }
    }

    /// Ten switches, alternating, each timed by the app's signpost. Opt-in, no baseline.
    func testRowSwitchLatencyMeasurement() async throws {
        try XCTSkipUnless(isMeasuring, "set TEST_RUNNER_PERCOLATOR_PERF=1 (scripts/perf.sh) to measure row switching")
        try await prepare()
        measureSwitches()
    }

    /// The same between two `LargeTranscript` sessions (#743): the switch the Agent tab's rebuild costs most in.
    func testLargeTranscriptRowSwitchLatencyMeasurement() async throws {
        try XCTSkipUnless(isMeasuring, "set TEST_RUNNER_PERCOLATOR_PERF=1 (scripts/perf.sh) to measure row switching")
        try await prepare(large: true)
        measureSwitches(phases: [Perf.Name.switchSurfaceBody, Perf.Name.switchTranscriptMake, Perf.Name.switchTranscriptFill])
    }

    /// `phases`: click-to-phase intervals measured beside the whole switch (#743), each one median per phase.
    private func measureSwitches(phases: [StaticString] = []) {
        let metrics: [XCTMetric] = ([Perf.Name.sessionSwitch] + phases).map {
            XCTOSSignpostMetric(subsystem: Perf.subsystem, category: Perf.Category.client, name: "\($0)")
        }
        let options = XCTMeasureOptions()
        options.iterationCount = 10
        var next = 0
        measure(metrics: metrics + [XCTClockMetric()], options: options) {
            next += 1
            do { try switchTo(Self.sessions[next % 2]) } catch { XCTFail("\(error)") }
        }
    }

    /// Two worktree sessions with a conversation each (plus, under load, a third running the build), the app showing
    /// the first. `large`: each conversation is `LargeTranscript` (its fake `claude` streams it, a daemon restart serves
    /// it from the store), then that session's own prompt, which tells the two transcripts apart.
    private func prepare(large: Bool = false) async throws {
        if large { try installLargeTranscriptFakeClaude() } else { try installRecordedFakeClaude() }
        let names = ["main"] + Self.sessions + (PerfLoad.isRequested ? ["load"] : [])
        let seed = try await daemon.seed(projectName: "demo", sessions: names)
        for (index, name) in Self.sessions.enumerated() {
            let agent = try XCTUnwrap(seed.sessions[index + 1].agents.first, "\(name) has no agent")
            agentTabs[name] = "\(agent.id)"
        }
        launchApp()
        if large { try await loadLargeConversations() }
        for name in Self.sessions {
            let row = element("session-row-\(name)")
            XCTAssertTrue(row.waitForExistence(timeout: 20), "no row for \(name)")
            row.click()
            if large {
                // Both sessions hold the same conversation: only their own agent tab tells them apart until their prompts.
                try expectShowing(name)
                XCTAssertTrue(
                    transcriptText(LargeTranscript.lastMarker).waitForExistence(timeout: 60), "\(name)'s large conversation never loaded"
                )
            }
            sendPrompt(Self.prompt(name))
            XCTAssertTrue(
                transcriptText(Self.prompt(name)).waitForExistence(timeout: 20), "\(name)'s prompt never showed in its transcript"
            )
            let reply = large ? LargeTranscript.writtenReply : "Hello from Claude."
            XCTAssertTrue(transcriptText(reply).waitForExistence(timeout: 20), "\(name)'s turn never finished")
        }
        if PerfLoad.isRequested, let session = seed.sessions.last {
            let load = PerfLoad()
            addTeardownBlock { load.stop() }
            try await load.start(daemon: daemon, in: session)
        }
        try switchTo(Self.sessions[0])
    }

    /// Each session's first prompt makes its fake `claude` stream `LargeTranscript`; a cleanly restarted daemon serves
    /// both conversations from its store (#869).
    private func loadLargeConversations() async throws {
        for name in Self.sessions {
            let row = element("session-row-\(name)")
            XCTAssertTrue(row.waitForExistence(timeout: 20), "no row for \(name)")
            row.click()
            sendPrompt("load-\(name)")
            XCTAssertTrue(transcriptText("load-\(name)").waitForExistence(timeout: 20), "\(name)'s load prompt never showed")
            XCTAssertTrue(
                transcriptText(LargeTranscript.lastMarker).waitForExistence(timeout: 60), "\(name)'s fake claude never streamed the conversation"
            )
        }
        try await daemon.stopForRestart()
        XCTAssertTrue(element("connection-banner").waitForExistence(timeout: 20))
        try await daemon.start()
        XCTAssertTrue(element("connection-banner").waitForNonExistence(timeout: 40))
    }

    /// `name`'s workspace is the one shown: its agent tab, and not the other session's.
    private func expectShowing(_ name: String) throws {
        let own = try XCTUnwrap(agentTabs[name])
        XCTAssertTrue(element("tab-agent:\(own)").waitForExistence(timeout: 20), "\(name)'s agent tab never showed")
        for (other, tab) in agentTabs where other != name {
            XCTAssertTrue(element("tab-agent:\(tab)").waitForNonExistence(timeout: 20), "\(other)'s agent tab still shows over \(name)")
        }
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
