#if os(macOS)
import Foundation
import Testing
@testable import PercolatorUI

/// The attach snapshot's round trip (#1386), UI half: each stream in `fixtures/terminal-snapshots.json` (written by
/// PercolatorCore's `TerminalSnapshotFixtureTests` from the daemon's libghostty mirror) fed straight into SwiftTerm, and
/// its snapshot painted the way a client paints an attach (reset, then replay), give the same `TerminalScreenState`:
/// cells with their styles and colours, cursor, alternate screen, DECCKM, Kitty flags, bracketed paste, mouse modes.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalSnapshotRoundTripTests {
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        let name: String
        let cols: Int
        let rows: Int
        let input: String
        let snapshot: String
        var testDescription: String { name }
    }

    nonisolated static let cases: [Case] = {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "fixtures/terminal-snapshots.json")
        return (try? JSONDecoder().decode([Case].self, from: Data(contentsOf: file))) ?? []
    }()

    @Test func theFixturesAreThere() {
        #expect(Self.cases.count >= 10)
    }

    @Test(arguments: TerminalSnapshotRoundTripTests.cases)
    func aSnapshotPaintsTheScreenItsBytesDo(_ testCase: Case) async {
        let driver = MacSwiftTermDriver()
        let direct = driver.make(cols: testCase.cols, rows: testCase.rows)
        direct.feed(Data(testCase.input.utf8))
        await direct.drained()

        let attached = driver.make(cols: testCase.cols, rows: testCase.rows)
        attached.setDaemonAnswersQueries(true)
        attached.feed(Data("leftover from before the attach\r\n\u{1B}[?1049h\u{1B}[?1h".utf8))
        attached.reset()
        attached.feedReplay(Data(testCase.snapshot.utf8))
        await attached.drained()

        let expected = direct.screen(), painted = attached.screen()
        #expect(painted.lines == expected.lines, "lines")
        #expect(painted.cursor == expected.cursor, "cursor")
        #expect(painted.modes == expected.modes, "modes")
        #expect(painted == expected, "cells (styles, colours, widths)")
    }
}
#endif
