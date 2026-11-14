import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1)))
struct OutputLogTests {
    static func log(_ text: String, maxLines: Int = OutputLog.defaultMaxLines, maxBytes: Int = OutputLog.defaultMaxBytes) -> OutputLog {
        var log = OutputLog(maxLines: maxLines, maxBytes: maxBytes)
        log.feed(Array(text.utf8))
        return log
    }

    // MARK: - Tail

    @Test func keepsLastLinesAndCountsEvicted() {
        let text = (1...10).map { "line \($0)\n" }.joined()
        let summary = Self.log(text, maxLines: 3).summary()
        #expect(summary.lines == ["line 8", "line 9", "line 10"])
        #expect(summary.dropped == 7)
    }

    @Test func byteBudgetEvictsOldestButKeepsNewestLine() {
        let summary = Self.log("aaaaaaaa\nbbbbbbbb\ncccccccc\n", maxBytes: 17).summary()
        #expect(summary.lines == ["bbbbbbbb", "cccccccc"])
        #expect(summary.dropped == 1)
        let huge = Self.log(String(repeating: "x", count: 100) + "\n", maxBytes: 10).summary()
        #expect(huge.lines.count == 1, "a single line over the byte budget is kept")
    }

    @Test func longStreamStaysBoundedAndCompacts() {
        var log = OutputLog(maxLines: 5, maxBytes: 1000)
        for index in 1...5000 { log.feed(Array("l\(index)\n".utf8)) }
        let summary = log.summary()
        #expect(summary.lines == ["l4996", "l4997", "l4998", "l4999", "l5000"])
        #expect(summary.dropped == 4995)
    }

    /// Every time-limit line counts, also once evicted from the kept tail; a line split across chunks counts once.
    @Test func countsTimeLimitLinesOverTheWholeStream() {
        var log = OutputLog(maxLines: 1, maxBytes: 1000)
        log.feed(Array("✘ Test a() recorded an issue at A.swift:1:1: Time limit was exceeded: 60.000 seconds\nother\n".utf8))
        log.feed(Array("✘ Test b() … Time limit was ex".utf8))
        #expect(log.summary().timeLimitHits == 1, "half a marker is no hit")
        log.feed(Array("ceeded: 60.000 seconds".utf8))
        #expect(log.summary().timeLimitHits == 2, "the summary completes the pending line")
        log.feed(Array("\n".utf8))
        #expect(log.summary().timeLimitHits == 2)
        #expect(Self.log("Time limit was\nexceeded\n").summary().timeLimitHits == 0)
    }

    @Test func lineSplitAcrossChunks() {
        var log = OutputLog()
        for chunk in ["hel", "lo wo", "rld\nsec", "ond\n"] { log.feed(Array(chunk.utf8)) }
        #expect(log.summary().lines == ["hello world", "second"])
    }

    @Test func multiByteCharacterSplitAcrossChunks() {
        var log = OutputLog()
        let bytes = Array("✔ done\n".utf8)
        log.feed(Array(bytes[..<1]))
        log.feed(Array(bytes[1...]))
        #expect(log.summary().lines == ["✔ done"])
    }

    @Test func noTrailingNewlineIsIncludedWithoutConsuming() {
        let log = Self.log("first\npartial")
        #expect(log.summary().lines == ["first", "partial"])
        #expect(log.summary().lines == ["first", "partial"], "summary does not mutate")
        var continued = log
        continued.feed(Array(" rest\n".utf8))
        #expect(continued.summary().lines == ["first", "partial rest"])
    }

    @Test func sourcesSplitLinesIndependently() {
        var log = OutputLog()
        log.feed(Array("out-a".utf8), source: 1)
        log.feed(Array("err-a\n".utf8), source: 2)
        log.feed(Array("out-b\n".utf8), source: 1)
        #expect(log.summary().lines == ["err-a", "out-aout-b"])
    }

    @Test func overlongLineIsTruncated() throws {
        let summary = Self.log(String(repeating: "z", count: OutputLog.maxLineBytes + 500) + "\nnext\n").summary()
        try #require(summary.lines.count == 2)
        #expect(summary.lines[0] == String(repeating: "z", count: OutputLog.maxLineBytes) + " …")
        #expect(summary.lines[1] == "next")
    }

    @Test func emptyOutput() {
        let summary = OutputLog().summary()
        #expect(summary == OutputLog.Summary(lines: [], dropped: 0, unfinishedTests: [], unfinishedSuites: []))
    }

    @Test func invalidUTF8AndBinaryBytesAreReplaced() {
        var log = OutputLog()
        log.feed([0x61, 0xFF, 0xFE, 0x62, 0x00, 0x01, 0x63, 0x0A, 0xC3, 0x0A])
        let lines = log.summary().lines
        #expect(lines == ["a\u{FFFD}\u{FFFD}bc", "\u{FFFD}"])
    }

    // MARK: - TerminalText

    @Test func stripsANSIAndControls() {
        #expect(TerminalText.clean("\u{1B}[1;31merror:\u{1B}[0m bad") == "error: bad")
        #expect(TerminalText.clean("\u{1B}]0;title\u{07}text") == "text")
        #expect(TerminalText.clean("\u{1B}]8;;http://x\u{1B}\\link\u{1B}]8;;\u{1B}\\") == "link")
        #expect(TerminalText.clean("\u{1B}(Bplain") == "plain")
        #expect(TerminalText.clean("a\tb\u{07}c") == "a\tbc")
        #expect(TerminalText.clean("line\r") == "line", "CRLF")
        #expect(TerminalText.clean("[1/3] a\r[2/3] b\r[3/3] c") == "[3/3] c", "progress overwrite")
        #expect(TerminalText.clean("unterminated \u{1B}[") == "unterminated ")
    }

    // MARK: - Unfinished tests

    /// `swift test` prints an SF Symbol and two spaces before `Test` (a stall report of a real Core run listed none, #496).
    @Test func swiftTestingWithTwoSpacesAfterTheSymbol() {
        let text = "􀟈  Test stuck() started.\n􀟈  Test done() started.\n􁁛  Test done() passed after 0.1 seconds.\n"
            + "􀟈  Suite Slow started.\n"
        let summary = Self.log(text).summary()
        #expect(summary.unfinishedTests == ["stuck()"])
        #expect(summary.unfinishedSuites == ["Slow"])
    }

    /// Lines captured from real `swift test` runs (hang reports, #602): a parameterized test finishes as `… with N test
    /// cases passed|failed …`, and its cases print `Test case passing … to <test> started.` with no finish line of their own.
    @Test func swiftTestingParameterizedTestsFinishWithTheirCases() {
        let text = """
            􀟈  Test aSnapshotTooBigForAFrameDropsOnlyTheWaitingJobsThatDontFit(kind:) started.
            􀟈  Test case passing 1 argument kind → "answer" to aSnapshotTooBigForAFrameDropsOnlyTheWaitingJobsThatDontFit(kind:) started.
            􀟈  Test case passing 1 argument kind → "push" to aSnapshotTooBigForAFrameDropsOnlyTheWaitingJobsThatDontFit(kind:) started.
            􀟈  Test aQuittingHostIsWaitedOutThenReplaced(unlinks:) started.
            􀟈  Test case passing 1 argument unlinks → false to aQuittingHostIsWaitedOutThenReplaced(unlinks:) started.
            􀟈  Test case passing 1 argument unlinks → true to aQuittingHostIsWaitedOutThenReplaced(unlinks:) started.
            􀟈  Test single(x:) started.
            􀟈  Test case passing 1 argument x → 1 to single(x:) started.
            􁁛  Test aSnapshotTooBigForAFrameDropsOnlyTheWaitingJobsThatDontFit(kind:) with 2 test cases passed after 1.620 seconds.
            􀢄  Test aQuittingHostIsWaitedOutThenReplaced(unlinks:) recorded an issue with 1 argument unlinks → false at \
            UnixSocketHostLauncherTests.swift:508:6: Time limit was exceeded: 60.000 seconds
            􀢄  Test aQuittingHostIsWaitedOutThenReplaced(unlinks:) with 2 test cases failed after 60.860 seconds with 2 issues.
            􁁛  Test single(x:) with 1 test case passed after 0.1 seconds.

            """
        let summary = Self.log(text).summary()
        #expect(summary.unfinishedTests.isEmpty)
    }

    /// A run hung inside one case: that case and its test stay listed, the finished parameterized test does not.
    @Test func swiftTestingHungParameterizedCaseIsListed() {
        let text = """
            􀟈  Test roundTripDecodes(codec:) started.
            􀟈  Test case passing 1 argument codec → .h264 to roundTripDecodes(codec:) started.
            􀟈  Test case passing 1 argument codec → .hevc to roundTripDecodes(codec:) started.
            􁁛  Test roundTripDecodes(codec:) with 2 test cases passed after 0.5 seconds.
            􀟈  Test archiveKillsEveryTerminalAndClearsThem(removeWorktree:) started.
            􀟈  Test case passing 1 argument removeWorktree → false to archiveKillsEveryTerminalAndClearsThem(removeWorktree:) started.

            """
        let summary = Self.log(text).summary()
        #expect(summary.unfinishedTests == [
            "case passing 1 argument removeWorktree → false to archiveKillsEveryTerminalAndClearsThem(removeWorktree:)",
            "archiveKillsEveryTerminalAndClearsThem(removeWorktree:)",
        ])
    }

    @Test func swiftTestingInterleavedParallelTests() {
        let text = """
            ◇ Suite AlphaTests started.
            ◇ Test first() started.
            ◇ Test second() started.
            ◇ Test third() started.
            ✔ Test second() passed after 0.010 seconds.
            ✘ Test third() recorded an issue at A.swift:3:5: Expectation failed
            ✘ Test third() failed after 0.020 seconds with 1 issue.
            ◇ Test fourth() started.

            """
        let summary = Self.log(text).summary()
        #expect(summary.unfinishedTests == ["fourth()", "first()"])
        #expect(summary.unfinishedSuites == ["AlphaTests"])
    }

    @Test func swiftTestingSymbolsColorsAndSkips() {
        // SF Symbols private-use glyphs and colors as a terminal run prints them.
        let text = "\u{1B}[90m\u{10017E}\u{1B}[0m Test \"Display name\" started.\n"
            + "\u{1B}[90m\u{10017E}\u{1B}[0m Test skippedOne() started.\n"
            + "\u{1B}[95m\u{10017F}\u{1B}[0m Test skippedOne() skipped: \"not today\"\n"
            + "◇ Test \"Reload failed after crash\" started.\n"
            + "✔ Test \"Reload failed after crash\" passed after 0.1 seconds.\n"
            + "✔ Suite Done passed after 1 seconds.\n"
            + "✔ Test run with 3 tests in 1 suite passed after 1 seconds.\n"
        let summary = Self.log(text).summary()
        #expect(summary.unfinishedTests == ["\"Display name\""])
        #expect(summary.unfinishedSuites.isEmpty, "finish without start is ignored")
    }

    @Test func xctestFormats() {
        let text = """
            Test Suite 'All tests' started at 2026-11-08 10:00:00.000.
            Test Suite 'SlotsTests.xctest' started at 2026-11-08 10:00:00.000.
            Test Case '-[SlotsTests.FooTests testA]' started.
            Test Case '-[SlotsTests.FooTests testA]' passed (0.001 seconds).
            Test Case '-[SlotsTests.FooTests testB]' started.
            /x/FooTests.swift:9: error: -[SlotsTests.FooTests testB] : XCTAssertTrue failed
            Test Case '-[SlotsTests.FooTests testB]' failed (0.002 seconds).
            Test Case '-[SlotsTests.FooTests testHang]' started.
            Test case 'BarTests/bar()' started on 'My Mac - xctest (123)'
            Test Suite 'SlotsTests.xctest' passed at 2026-11-08 10:00:01.000.

            """
        let summary = Self.log(text).summary()
        #expect(summary.unfinishedTests == ["BarTests/bar()", "-[SlotsTests.FooTests testHang]"])
        #expect(summary.unfinishedSuites == ["All tests"])
    }

    @Test func noneStarted() {
        let summary = Self.log("Compiling Foo.swift\nBuild complete!\nTest Suite without quotes\n").summary()
        #expect(summary.unfinishedTests.isEmpty && summary.unfinishedSuites.isEmpty)
    }

    @Test func startLineWithoutNewlineCounts() {
        #expect(Self.log("◇ Test hangs() started.").summary().unfinishedTests == ["hangs()"])
    }

    @Test func testsBeyondTheTailAreStillTracked() {
        var text = "◇ Test early() started.\n"
        text += (1...500).map { "noise \($0)\n" }.joined()
        let summary = Self.log(text, maxLines: 10).summary()
        #expect(summary.lines.count == 10)
        #expect(summary.unfinishedTests == ["early()"])
    }

    @Test func repeatedStartsNeedAsManyFinishes() {
        let text = "◇ Test again() started.\n◇ Test again() started.\n✔ Test again() passed after 0.1 seconds.\n"
        #expect(Self.log(text).summary().unfinishedTests == ["again()"])
    }

    @Test func limitAndTrackerBound() {
        var text = (1...600).map { "◇ Test t\($0)() started.\n" }.joined()
        text += "✔ Test t600() passed after 0.1 seconds.\n"
        let summary = Self.log(text).summary(limit: 3)
        #expect(summary.unfinishedTests == ["t599()", "t598()", "t597()"])
        var progress = TestProgress()
        for index in 1...600 { progress.consume(line: "◇ Test t\(index)() started.") }
        #expect(progress.unfinished(.test, limit: 1000).count == TestProgress.maxTracked)
        #expect(!progress.unfinished(.test, limit: 1000).contains("t1()"), "oldest evicted")
    }

    // MARK: - Report sections

    @Test func reportSections() {
        let summary = Self.log("◇ Test hangs() started.\nhello\n").summary()
        let text = HangReport.outputSections(summary)
        #expect(text.contains("\(HangReport.unfinishedTestsHeading)\n  hangs()\n\n"))
        #expect(text.contains("== suites started, not finished (most recent first) ==\n  (none seen)\n"))
        #expect(text.hasSuffix("== last output (2 lines) ==\n◇ Test hangs() started.\nhello\n"))
        #expect(HangReport.unfinishedTestsLine(summary) == "xcslot: tests started, not finished: hangs()")
        let dropped = HangReport.outputSections(Self.log("a\nb\nc\n", maxLines: 1).summary())
        #expect(dropped.contains("== last output (1 lines; 2 earlier lines dropped) ==\nc\n"))
    }

    @Test func reportSectionsWithoutOutput() {
        let empty = HangReport.outputSections(OutputLog().summary())
        #expect(empty.contains("\(HangReport.unfinishedTestsHeading)\n  (none seen)\n"))
        #expect(empty.hasSuffix("== last output (0 lines) ==\n(no output)\n"))
        #expect(HangReport.unfinishedTestsLine(OutputLog().summary()) == nil)
        let uncaptured = HangReport.outputSections(nil)
        #expect(uncaptured.contains("(unknown: output not captured)"))
        #expect(uncaptured.contains("(not captured: "))
        #expect(HangReport.unfinishedTestsLine(nil) == nil)
    }
}
