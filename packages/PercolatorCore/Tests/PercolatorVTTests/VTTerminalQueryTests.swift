import PercolatorVT
import Testing

/// A mirror answers terminal queries byte-exactly through its replies (ADR 0049, #1385); nothing else produces bytes.
@Suite(.timeLimit(.minutes(1))) struct VTTerminalQueryTests {
    static let esc = "\u{1B}"

    static func terminal(columns: UInt16 = 80, rows: UInt16 = 24) throws -> VTTerminal {
        try VTTerminal(columns: columns, rows: rows, version: "Percolator 26.5")
    }

    static func replies(to text: String, on terminal: VTTerminal) -> String {
        String(decoding: terminal.write(Array(text.utf8)), as: UTF8.self)
    }

    @Test(arguments: [
        ("\u{1B}[c", "\u{1B}[?62;22c"),
        ("\u{1B}[>c", "\u{1B}[>1;0;0c"),
        ("\u{1B}[=c", "\u{1B}P!|00000000\u{1B}\\"),
        ("\u{1B}[5n", "\u{1B}[0n"),
        ("\u{1B}[?2004$p", "\u{1B}[?2004;2$y"),
        ("\u{1B}[>q", "\u{1B}P>|Percolator 26.5\u{1B}\\"),
    ])
    func queryIsAnsweredOnce(query: String, answer: String) throws {
        let terminal = try Self.terminal()
        #expect(Self.replies(to: query, on: terminal) == answer)
    }

    @Test func cursorPositionReportFollowsTheCursor() throws {
        let terminal = try Self.terminal()
        #expect(Self.replies(to: "ab\r\ncd\(Self.esc)[6n", on: terminal) == "\(Self.esc)[2;3R")
    }

    @Test func modeReportFollowsTheMode() throws {
        let terminal = try Self.terminal()
        #expect(Self.replies(to: "\(Self.esc)[?2004h\(Self.esc)[?2004$p", on: terminal) == "\(Self.esc)[?2004;1$y")
    }

    @Test func graphemeClusteringIsOnByDefault() throws {
        let terminal = try Self.terminal()
        #expect(Self.replies(to: "\(Self.esc)[?2027$p", on: terminal) == "\(Self.esc)[?2027;1$y")
    }

    @Test func plainTextProducesNoReply() throws {
        let terminal = try Self.terminal()
        #expect(terminal.write(Array("hello \(Self.esc)[1mworld\(Self.esc)[0m\r\n".utf8)).isEmpty)
    }

    @Test func dynamicColoursAreTheThemes() throws {
        let terminal = try Self.terminal()
        terminal.setColors(
            foreground: VTColor(red: 0xFF, green: 0xFE, blue: 0x01), background: VTColor(red: 0x1E, green: 0x1E, blue: 0x1E),
            cursor: VTColor(red: 0x10, green: 0x20, blue: 0x30)
        )
        #expect(Self.replies(to: "\(Self.esc)]10;?\u{07}", on: terminal) == "\(Self.esc)]10;rgb:ffff/fefe/0101\u{07}")
        #expect(Self.replies(to: "\(Self.esc)]11;?\(Self.esc)\\", on: terminal) == "\(Self.esc)]11;rgb:1e1e/1e1e/1e1e\(Self.esc)\\")
        #expect(Self.replies(to: "\(Self.esc)]12;?\u{07}", on: terminal) == "\(Self.esc)]12;rgb:1010/2020/3030\u{07}")
    }

    @Test func colourSchemeQueryReportsTheScheme() throws {
        let terminal = try Self.terminal()
        #expect(Self.replies(to: "\(Self.esc)[?996n", on: terminal) == "\(Self.esc)[?997;1n")
        terminal.colorScheme = .light
        #expect(Self.replies(to: "\(Self.esc)[?996n", on: terminal) == "\(Self.esc)[?997;2n")
    }

    /// 997 pushes go out only to a program that set mode 2031.
    @Test func colourSchemeReportNeedsMode2031() throws {
        let terminal = try Self.terminal()
        #expect(terminal.colorSchemeReport().isEmpty)
        _ = terminal.write(Array("\(Self.esc)[?2031h".utf8))
        terminal.colorScheme = .light
        #expect(String(decoding: terminal.colorSchemeReport(), as: UTF8.self) == "\(Self.esc)[?997;2n")
        _ = terminal.write(Array("\(Self.esc)[?2031l".utf8))
        #expect(terminal.colorSchemeReport().isEmpty)
    }

    @Test func resizeChangesTheReportedSize() throws {
        let terminal = try Self.terminal(columns: 20, rows: 5)
        try terminal.resize(columns: 30, rows: 8)
        #expect(Self.replies(to: "\(Self.esc)[8;100H\(Self.esc)[6n", on: terminal) == "\(Self.esc)[8;30R")
        #expect(throws: VTError.self) { try terminal.resize(columns: 0, rows: 8) }
    }

    /// Scrollback is bounded by lines, not by the library's one-page byte default. History is pruned in whole pages, so
    /// a little under the limit survives (8,935 of 10,000 on `vt-1.1.0`).
    @Test func scrollbackKeepsTheConfiguredLines() throws {
        let terminal = try VTTerminal(columns: 40, rows: 5, scrollbackLines: 10_000)
        let lines = (0 ..< 30_000).map { "line \($0)" }
        _ = terminal.write(Array(lines.joined(separator: "\r\n").utf8))
        #expect(terminal.scrollbackRows >= 8_000, "scrollback rows: \(terminal.scrollbackRows)")
        #expect(terminal.scrollbackRows < 30_000)
    }

    @Test func idleCompressionShrinksResidentMemory() throws {
        let terminal = try VTTerminal(columns: 80, rows: 24, scrollbackLines: 10_000)
        let lines = (0 ..< 10_000).map { "compressible line \($0 % 10) xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" }
        _ = terminal.write(Array(lines.joined(separator: "\r\n").utf8))
        let before = terminal.residentBytes
        #expect(before > 0)
        var steps = 0
        while terminal.compress() == .pending, steps < 10_000 { steps += 1 }
        #expect(terminal.residentBytes < before)
    }
}
