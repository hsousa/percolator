import Foundation
import Testing
@testable import PercolatorCore

/// The attach snapshot's round trip (#1386), Core half: each stream fed into a mirror and snapshotted, written to
/// `fixtures/terminal-snapshots.json`. `PercolatorUI`'s `TerminalSnapshotRoundTripTests` feeds each stream and its
/// snapshot into SwiftTerm and checks both give the same `TerminalScreenState`. Neither package links the other's engine,
/// so the file is the handoff. Regenerate after a libghostty bump or a snapshot change:
/// `PERCOLATOR_RECORD_SNAPSHOTS=1 scripts/test.sh PercolatorCore --filter TerminalSnapshotFixtureTests`.
@Suite(.timeLimit(.minutes(1))) struct TerminalSnapshotFixtureTests {
    struct Case: Codable, Equatable {
        let name: String
        let cols: UInt16
        let rows: UInt16
        let input: String
        let snapshot: String
    }

    static let file = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "fixtures/terminal-snapshots.json")

    static let esc = "\u{1B}"

    /// Synthetic, deterministic streams (never recordings): the #336 fixture families.
    static let streams: [(name: String, cols: UInt16, rows: UInt16, input: String)] = {
        let e = esc
        return [
            ("mirror-fixtures", 40, 10, TerminalMirrorFixtures.streams.joined()),
            ("ink-redraw", 40, 8, TerminalMirrorFixtures.streams.prefix(3).joined()),
            ("alternate-screen", 30, 6, "$ ls\r\nfile\r\n$ vim\r\n\(e)[?1049h\(e)[H\(e)[2Jhello vim\(e)[2;1H\(e)[94m~\(e)[39m\(e)[6;1Hstatus\(e)[1;6H"),
            ("decckm-keypad", 30, 4, "\(e)[?1h\(e)=app keys"),
            ("kitty-keyboard", 30, 4, "\(e)[>1u\(e)[>5ukitty"),
            ("bracketed-paste", 30, 4, "\(e)[?2004hpaste on"),
            ("mouse-modes", 30, 4, "\(e)[?1002h\(e)[?1006hmouse"),
            ("mouse-any-motion", 30, 4, "\(e)[?1003h\(e)[?1006hmotion"),
            ("wide-and-emoji", 20, 4, "a界b👍e\u{301}!\r\n🇵🇹 flag\r\n👩‍💻 zwj"),
            ("truecolor", 30, 4, "\(e)[38;2;215;119;87mfg\(e)[0m \(e)[48;2;10;20;30mbg\(e)[0m \(e)[1;3;4mstyled\(e)[0m \(e)[38;5;196mindexed\(e)[0m"),
            ("scrollback", 20, 4, (1 ... 12).map { "line \($0)" }.joined(separator: "\r\n")),
            ("soft-wrap", 10, 4, "abcdefghijklmnopqrstuvwxy\r\n$ "),
            ("hidden-cursor", 20, 4, "\(e)[?25lno cursor\(e)[2;3H"),
            ("color-scheme-updates", 20, 4, "\(e)[?2031hscheme"),
        ]
    }()

    static func generate() async throws -> [Case] {
        var cases: [Case] = []
        for stream in streams {
            let mirror = try TerminalMirror(columns: stream.cols, rows: stream.rows, theme: .default)
            mirror.feed(Data(stream.input.utf8), answering: false)
            let snapshot = String(decoding: await mirror.enqueueSnapshot().value() ?? [], as: UTF8.self)
            cases.append(Case(name: stream.name, cols: stream.cols, rows: stream.rows, input: stream.input, snapshot: snapshot))
        }
        return cases
    }

    @Test func theCheckedInSnapshotsMatchTheMirror() async throws {
        let generated = try await Self.generate()
        if ProcessInfo.processInfo.environment["PERCOLATOR_RECORD_SNAPSHOTS"] == "1" {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try (encoder.encode(generated) + Data("\n".utf8)).write(to: Self.file)
        }
        let stored = try JSONDecoder().decode([Case].self, from: Data(contentsOf: Self.file))
        #expect(stored == generated, "fixtures/terminal-snapshots.json is stale: rerun with PERCOLATOR_RECORD_SNAPSHOTS=1")
    }
}
