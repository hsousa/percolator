import XCTest

/// A long, table-heavy conversation (`LargeTranscript`, ~5.8 MB) loaded the way a daemon restart loads it, from its
/// conversation store, then scrolled with real scroll-wheel events (#106). The functional tests always run; the hitch
/// measurements (over the table-heavy answers; into an earlier page as it lands, #768) run only with `PERCOLATOR_PERF=1`
/// in the test runner's environment (`scripts/perf.sh`).
final class TranscriptScrollPerfUITests: PercolatorUITestCase {
    /// Points per scroll-wheel call when travelling the whole transcript.
    private static let travelStep: CGFloat = 8000
    /// Points per scroll-wheel call in the measured sequence, and how many calls each way: about the height of the four
    /// `/context` answers near the bottom.
    private static let measureStep: CGFloat = 1500
    private static let measureSteps = 12

    /// The table's scroll view. The `transcript` id is on the SwiftUI representable too, so a typed query picks one element.
    /// Every text lookup below is scoped to it: a whole-app query walks the sidebar and the rest of the window.
    private var transcript: XCUIElement { app.scrollViews["transcript"].firstMatch }

    private var isMeasuring: Bool { ProcessInfo.processInfo.environment["PERCOLATOR_PERF"] == "1" }
    /// The seeded sessions: the root session, then (under `PerfLoad`) the worktree the load builds in.
    private var seed: TestDaemon.Seed?

    /// Measuring: git status on, as in a real daemon (`PerfLoad`'s build churn costs what it costs there).
    override func makeDaemon() throws -> TestDaemon {
        try TestDaemon(gitStatus: ProcessInfo.processInfo.environment["PERCOLATOR_PERF"] == "1")
    }

    /// Scrolls to the top with the wheel (loading every earlier page on the way) until the first prompt is in view, then
    /// back to the bottom until the last answer is.
    func testALargeTranscriptScrollsToTheFirstMessageAndBack() async throws {
        let last = try await loadLargeConversation()
        let up = upwardSign(from: last)

        let first = text(containing: LargeTranscript.firstMarker)
        let climb = try await scrollToTop(until: first, up: up, timeout: 360)
        XCTAssertTrue(
            isVisible(first),
            "the first prompt never came into view after \(climb.steps) scrolls and \(climb.pages) earlier pages "
                + "(load-earlier seen: \(climb.sawLoadEarlier)); static texts: \(staticTexts())"
        )
        XCTAssertGreaterThanOrEqual(climb.pages, 1, "the first prompt was in the snapshot: the transcript is too small to exercise paging")

        let descent = scrollToBottom(until: last, up: up, timeout: 420)
        XCTAssertTrue(isVisible(last), "the last answer never came back into view after \(descent) scrolls (scroll bar at \(scrollPosition())); static texts: \(staticTexts())")
    }

    /// Hitches while scrolling up and back down over the `/context` answers near the bottom, under `PerfLoad` when
    /// `PERCOLATOR_PERF_LOAD=1`. Opt-in, no baseline (`scripts/perf.sh`).
    func testScrollingOverTableHeavyAnswersHitchMeasurement() async throws {
        try XCTSkipUnless(isMeasuring, "set TEST_RUNNER_PERCOLATOR_PERF=1 (scripts/perf.sh) to measure scroll hitches")
        let last = try await loadLargeConversation(loadSession: PerfLoad.isRequested)
        if PerfLoad.isRequested, let session = seed?.sessions.last {
            let load = PerfLoad()
            addTeardownBlock { load.stop() }
            try await load.start(daemon: daemon, in: session)
        }
        let up = upwardSign(from: last)
        _ = scrollToBottom(until: last, up: up, timeout: 30)
        XCTAssertTrue(isVisible(last), "the last answer is not in view before measuring")

        let options = XCTMeasureOptions()
        options.iterationCount = 5
        let transcript = transcript
        measure(metrics: [XCTHitchMetric(application: app), XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: options) {
            for _ in 0 ..< Self.measureSteps { transcript.scroll(byDeltaX: 0, deltaY: up * Self.measureStep) }
            for _ in 0 ..< Self.measureSteps { transcript.scroll(byDeltaX: 0, deltaY: -up * Self.measureStep) }
        }
    }

    /// The sequence `testScrollingIntoAnEarlierPageHitchMeasurement` measures, once per daemon restart: Load earlier is
    /// offered again after each restart (the app starts again from the newest window), and its page lands.
    func testAnEarlierPageLandsWhileScrollingAfterEachRestart() async throws {
        let last = try await loadLargeConversation()
        let up = upwardSign(from: last)
        for round in 1 ... 2 {
            if round > 1 { restartDaemon(showing: last, up: up) }
            XCTAssertTrue(scrollUpToLoadEarlier(up: up, timeout: 120), "round \(round): load-earlier never came into view; static texts: \(staticTexts())")
            scrollIntoTheEarlierPage(up: up)
            expectTheEarlierPageLanded("round \(round)")
        }
    }

    /// Hitches while an earlier page lands under the wheel (#768): Load earlier clicked at the top of the newest window,
    /// then scrolled up into the page and back down without waiting for it, so its rows are inserted and laid out (their
    /// layouts are cold) while the transcript scrolls. What has landed by which scroll is the app's and the daemon's
    /// timing. Each iteration first restarts the daemon, unmeasured: the app then holds the newest window only and
    /// dropped the page's rows and layouts. Under `PerfLoad` when `PERCOLATOR_PERF_LOAD=1`. Opt-in, no baseline
    /// (`scripts/perf.sh`).
    func testScrollingIntoAnEarlierPageHitchMeasurement() async throws {
        try XCTSkipUnless(isMeasuring, "set TEST_RUNNER_PERCOLATOR_PERF=1 (scripts/perf.sh) to measure scroll hitches")
        let last = try await loadLargeConversation(loadSession: PerfLoad.isRequested)
        if PerfLoad.isRequested, let session = seed?.sessions.last {
            let load = PerfLoad()
            addTeardownBlock { load.stop() }
            try await load.start(daemon: daemon, in: session)
        }
        let up = upwardSign(from: last)

        let options = XCTMeasureOptions()
        options.iterationCount = 5
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        var iteration = 0
        measure(metrics: [XCTHitchMetric(application: app), XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: options) {
            iteration += 1
            restartDaemon(showing: last, up: up)
            XCTAssertTrue(scrollUpToLoadEarlier(up: up, timeout: 120), "iteration \(iteration): load-earlier never came into view")
            startMeasuring()
            scrollIntoTheEarlierPage(up: up)
            stopMeasuring()
            expectTheEarlierPageLanded("iteration \(iteration)")
        }
    }

    /// A wheel turned over a code block (a horizontal scroller) or a table scrolls the transcript (#550).
    func testWheelOverACodeBlockOrTableScrollsTheTranscript() async throws {
        let last = try await loadLargeConversation()
        let up = upwardSign(from: last)
        _ = scrollToBottom(until: last, up: up, timeout: 30)

        // The `bash` code blocks of the newest exchanges (`LargeTranscript.markdown`, exchange % 3 == 2); a lookup by text,
        // not by the `code-block` id: an untyped id query over the transcript times out in the VM.
        let codeLines = stride(from: LargeTranscript.exchangeCount, to: 30, by: -3).map { "swift test --filter Module\($0)Tests" }
        let code = try XCTUnwrap(scrollUp(untilOneOf: codeLines, up: up), "no code block in view")
        try await expectWheelScrollsTheTranscript(over: code, up: up, "a wheel over a code block didn't scroll the transcript")

        _ = scrollToBottom(until: last, up: up, timeout: 30)
        let names = ["Ski", "Mem", "Cus", "MCP", "Est"].flatMap { section in [5, 20, 35].map { "item-\($0)-\(section)" } }
        let cell = try XCTUnwrap(scrollUp(untilOneOf: names, up: up), "no table cell in view")
        try await expectWheelScrollsTheTranscript(over: cell, up: up, "a wheel over a table didn't scroll the transcript")
    }

    /// Scrolls up in steps until a static text containing one of `texts` is in view and hittable (not under the
    /// toolbar, which the transcript scrolls beneath); nil after 20 steps.
    private func scrollUp(untilOneOf texts: [String], up: CGFloat) -> XCUIElement? {
        for _ in 0 ..< 20 {
            // Every match, not the first: drawn rows (ADR 0014) are in the tree however far, and the context tables
            // repeat their cell names (exchanges 4, 46, 50, 54, 58).
            let matches = texts.lazy.flatMap { text in
                self.transcript.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text))
                    .allElementsBoundByIndex
            }
            if let shown = matches.first(where: { isVisible($0) && $0.isHittable }) { return shown }
            transcript.scroll(byDeltaX: 0, deltaY: up * 400)
        }
        return nil
    }

    /// Turns the wheel with the pointer over `element` and expects the element to move with the transcript.
    private func expectWheelScrollsTheTranscript(over element: XCUIElement, up: CGFloat, _ message: String) async throws {
        let before = element.frame.minY
        element.scroll(byDeltaX: 0, deltaY: up * 150)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertGreaterThan(abs(element.frame.minY - before), 5, message)
    }

    // MARK: Loading

    /// Streams the large conversation as a first prompt's turn, restarts the daemon cleanly (it then serves the
    /// conversation from its store, newest 1 MiB first, older pages on demand) and waits until the app shows its last
    /// answer at the bottom. Returns that answer. `loadSession` adds a worktree session for `PerfLoad` to build in.
    private func loadLargeConversation(loadSession: Bool = false) async throws -> XCUIElement {
        let template = try installLargeTranscriptFakeClaude()
        let size = (try FileManager.default.attributesOfItem(atPath: template.path)[.size] as? Int) ?? 0
        XCTAssertGreaterThan(size, 5_000_000, "the transcript must exceed the daemon's 4 MiB snapshot budget, so earlier items page in")
        seed = try await daemon.seed(projectName: "demo", sessions: loadSession ? ["main", "load"] : ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("load")
        element("composer-send").click()
        let last = text(containing: LargeTranscript.lastMarker)
        XCTAssertTrue(last.waitForExistence(timeout: 60), "the fake claude never streamed the conversation; static texts: \(staticTexts())")

        // Clean, so the store holds the whole turn; the restarted daemon pages the conversation in from it (#869).
        restartDaemon(clean: true)

        XCTAssertTrue(
            last.waitForExistence(timeout: 60),
            "the conversation did not load again after the restart; static texts: \(staticTexts()); "
                + "daemon log tail:\n\(daemon.logText().suffix(4000))"
        )
        let deadline = Date().addingTimeInterval(10)
        while !isVisible(last), Date() < deadline { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertTrue(isVisible(last), "the last answer is not in view at the bottom")
        return last
    }

    /// Kills the daemon (`clean`: stops it with `daemon.shutdown`, saving what it holds) and starts it again, waiting
    /// until the app is connected to the new one. Synchronous (a `measure` block can't await): the stop and start run
    /// detached while this waits on the main run loop.
    private func restartDaemon(clean: Bool = false) {
        let daemon: TestDaemon = daemon
        if clean {
            let stopped = XCTestExpectation(description: "the daemon stopped")
            Task.detached {
                do {
                    try await daemon.stopForRestart()
                    stopped.fulfill()
                } catch {
                    XCTFail("the daemon did not stop cleanly: \(error)")
                }
            }
            XCTAssertEqual(XCTWaiter().wait(for: [stopped], timeout: 30), .completed, "the daemon did not stop; log tail:\n\(daemon.logText().suffix(4000))")
        } else {
            daemon.kill()
        }
        XCTAssertTrue(element("connection-banner").waitForExistence(timeout: 20), "the app never noticed the daemon was gone")
        let started = XCTestExpectation(description: "the daemon started again")
        Task.detached {
            // A failed start fulfills nothing: the wait below reports it with the daemon's log.
            guard (try? await daemon.start()) != nil else { return }
            started.fulfill()
        }
        XCTAssertEqual(
            XCTWaiter().wait(for: [started], timeout: 30), .completed, "the daemon did not start again; log tail:\n\(daemon.logText().suffix(4000))"
        )
        XCTAssertTrue(element("connection-banner").waitForNonExistence(timeout: 40), "the app never connected to the restarted daemon")
    }

    /// The same, then back at the bottom of the conversation the restarted daemon serves: the newest window, with
    /// `last` in view.
    private func restartDaemon(showing last: XCUIElement, up: CGFloat) {
        restartDaemon()
        XCTAssertTrue(last.waitForExistence(timeout: 60), "the conversation did not load again after the restart; static texts: \(staticTexts())")
        _ = scrollToBottom(until: last, up: up, timeout: 30)
        XCTAssertTrue(isVisible(last), "the last answer is not in view after the restart")
    }

    // MARK: Scrolling

    /// The transcript's Load earlier button (its first row while the daemon holds older items).
    private var loadEarlier: XCUIElement { transcript.descendants(matching: .any).matching(identifier: "load-earlier").firstMatch }

    /// Scrolls toward the top until `load-earlier` is in view and enabled, or `timeout`; never clicks it.
    private func scrollUpToLoadEarlier(up: CGFloat, timeout: TimeInterval) -> Bool {
        let loadEarlier = loadEarlier
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isVisible(loadEarlier), loadEarlier.isEnabled { return true }
            transcript.scroll(byDeltaX: 0, deltaY: up * Self.travelStep)
        }
        return false
    }

    /// Clicks `load-earlier` (in view) and, without waiting for its page, turns the wheel up into it and back down. No
    /// lookups in between: each costs the app seconds of accessibility work, which is not scrolling.
    private func scrollIntoTheEarlierPage(up: CGFloat) {
        let transcript = transcript
        loadEarlier.click()
        for _ in 0 ..< Self.measureSteps { transcript.scroll(byDeltaX: 0, deltaY: up * Self.measureStep) }
        for _ in 0 ..< Self.measureSteps { transcript.scroll(byDeltaX: 0, deltaY: -up * Self.measureStep) }
    }

    /// The page asked for by `scrollIntoTheEarlierPage` landed: the button is no longer busy (back for a further page, or
    /// gone), and it left the viewport, above the rows the page put before the ones in view.
    private func expectTheEarlierPageLanded(_ what: String) {
        let loadEarlier = loadEarlier
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false OR enabled == true"), object: loadEarlier)
        XCTAssertEqual(XCTWaiter().wait(for: [settled], timeout: 20), .completed, "\(what): the earlier page never finished loading")
        XCTAssertFalse(isVisible(loadEarlier), "\(what): load-earlier is still in view, so no rows landed above the viewport; static texts: \(staticTexts())")
    }

    /// The sign of `deltaY` that scrolls toward the top, found by trying from the bottom: a scroll toward the top moves the
    /// last answer down (or out of view), one toward the bottom moves nothing.
    private func upwardSign(from last: XCUIElement) -> CGFloat {
        let before = last.frame.minY
        transcript.scroll(byDeltaX: 0, deltaY: Self.travelStep)
        return !isVisible(last) || last.frame.minY > before + 1 ? 1 : -1
    }

    /// Scrolls toward the top, clicking `load-earlier` whenever it is in view, until `target` is in view or `timeout`.
    /// Like `scrollToBottom`, it looks only every `checkEvery` scrolls (each lookup costs seconds over the /context
    /// tables); scrolling past the top in between is harmless, the view stops there.
    private func scrollToTop(
        until target: XCUIElement, up: CGFloat, timeout: TimeInterval, checkEvery: Int = 4
    ) async throws -> (steps: Int, pages: Int, sawLoadEarlier: Bool) {
        let loadEarlier = loadEarlier
        let deadline = Date().addingTimeInterval(timeout)
        var steps = 0, pages = 0, sawLoadEarlier = false
        while Date() < deadline {
            if steps % checkEvery != 0 {
                transcript.scroll(byDeltaX: 0, deltaY: up * Self.travelStep)
                steps += 1
                continue
            }
            if isVisible(target) { break }
            if isVisible(loadEarlier) {
                sawLoadEarlier = true
                if loadEarlier.isEnabled {
                    // Each page is up to 200 items / 4 MiB; more than a handful means the button no longer prepends anything.
                    XCTAssertLessThan(pages, 10, "load-earlier was clicked \(pages) times without reaching the first prompt; static texts: \(staticTexts())")
                    loadEarlier.click()
                    pages += 1
                    // The page lands above the viewport: the button turns busy, then comes back (more to load) or goes away.
                    try await Task.sleep(for: .milliseconds(300))
                    let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false OR enabled == true"), object: loadEarlier)
                    XCTAssertEqual(XCTWaiter().wait(for: [settled], timeout: 20), .completed, "the earlier page never finished loading")
                    continue
                }
            }
            transcript.scroll(byDeltaX: 0, deltaY: up * Self.travelStep)
            steps += 1
        }
        return (steps, pages, sawLoadEarlier)
    }

    /// Scrolls toward the bottom until `target` is in view or `timeout`; returns the number of scrolls. The target is looked
    /// for every `checkEvery` scrolls only: in the VM a wheel call moves the view far less than its delta, and each lookup
    /// with a /context table on screen costs seconds.
    private func scrollToBottom(until target: XCUIElement, up: CGFloat, timeout: TimeInterval, checkEvery: Int = 4) -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        var steps = 0
        while Date() < deadline {
            if steps % checkEvery == 0, isVisible(target) { break }
            transcript.scroll(byDeltaX: 0, deltaY: -up * Self.travelStep)
            steps += 1
        }
        return steps
    }

    /// The transcript's vertical scroll bar position (0 top, 1 bottom), for a failure message: tells a slow descent from a
    /// stuck one.
    private func scrollPosition() -> String {
        String(describing: transcript.scrollBars.firstMatch.value ?? "none")
    }

    // MARK: Queries

    /// A static text whose label, or value (selectable text exposes its string there), contains `text`.
    private func text(containing text: String) -> XCUIElement {
        transcript.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    /// Whether `element` exists and overlaps the transcript's viewport (the table keeps a few rows beyond it). `exists`
    /// first (one query; `snapshot()` retries a missing element three times), then the frame from a snapshot, which
    /// returns nil rather than failing when the table re-hosted the row in between (a page landing, a placeholder upgraded).
    private func isVisible(_ element: XCUIElement) -> Bool {
        guard element.exists, let frame = try? element.snapshot().frame else { return false }
        let overlap = frame.intersection(transcript.frame)
        return !overlap.isNull && overlap.height > 0
    }

    /// The start of the transcript's accessibility tree, for a failure message only: one snapshot (fetching each static
    /// text in turn costs one snapshot per element, half an hour over the /context tables in the VM).
    private func staticTexts() -> String {
        String(transcript.debugDescription.prefix(3000))
    }
}
