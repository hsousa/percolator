import Foundation
@testable import PercolatorUI

/// The conformance fixtures (#336). Synthetic: each reproduces the sequences its program emits, small enough to read,
/// with the expected screen worked out by hand (40×10 unless a case says otherwise).
enum TerminalFixtures {
    static let esc = "\u{1B}"
    typealias Case = TerminalConformanceCase
    typealias Modes = TerminalScreenState.Modes
    typealias Position = TerminalScreenState.Position

    static func modes(_ change: (inout Modes) -> Void) -> Modes {
        var modes = Modes()
        change(&modes)
        return modes
    }

    static let all: [Case] = [
        claudeTUI, vim, kittyKeyboardAndBracketedPaste, resizeDuringTUI, replayThenLive, wideEmojiCombining,
        fontChangeKeepsModes, themeSwitch,
    ]

    /// An Ink TUI as Claude Code draws it: inline (no alternate screen), bracketed paste and focus reports on, the
    /// cursor hidden, frames wrapped in synchronized output (DEC 2026), 24-bit colour, and a redraw that erases the
    /// previous frame line by line (`CSI 2K`, `CSI 1A`) before painting the next.
    static let claudeTUI = Case(
        name: "Claude TUI",
        provenance: "Claude Code (Ink): DEC 2004/1004/25/2026, SGR 38;2, Ink's erase-lines redraw",
        steps: [
            .feed("\(esc)[?2004h\(esc)[?1004h\(esc)[?25l"),
            .feed("\(esc)[?2026h\(esc)[38;2;215;119;87m✻\(esc)[39m \(esc)[1mWelcome\(esc)[22m\r\n\(esc)[2m> \(esc)[22mhello\r\n\(esc)[?2026l"),
            .expect(.init(
                lines: ["✻ Welcome", "> hello", ""],
                cells: [
                    .init(col: 0, row: 0, text: "✻", foreground: .rgb(red: 215, green: 119, blue: 87)),
                    .init(col: 2, row: 0, text: "W", style: .bold, foreground: .standard),
                    .init(col: 0, row: 1, text: ">", style: .dim),
                    .init(col: 2, row: 1, text: "h", style: []),
                ],
                cursor: Position(col: 0, row: 2),
                modes: modes { $0.bracketedPaste = true }
            )),
            .feed("\(esc)[?2026h\(esc)[2K\(esc)[1A\(esc)[2K\(esc)[G\(esc)[38;2;215;119;87m✻\(esc)[39m \(esc)[1mThinking…\(esc)[22m\r\n\(esc)[?2026l"),
            .expect(.init(
                lines: ["✻ Welcome", "✻ Thinking…", ""],
                cells: [.init(col: 10, row: 1, text: "…", width: 1, style: .bold)],
                cursor: Position(col: 0, row: 2)
            )),
        ]
    )

    /// vim opening a file and quitting: alternate screen (1049), application cursor keys and keypad, `~` filler rows in
    /// colour, an inverse status line; leaving restores the shell's screen and modes.
    static let vim = Case(
        name: "vim",
        provenance: "vim 9 (xterm terminfo): smcup 1049, smkx (?1h, =), SGR 94 filler, SGR 7 status, rmkx, rmcup",
        steps: [
            .feed("$ vim notes.txt\r\n"),
            .feed("\(esc)[?1049h\(esc)[?1h\(esc)=\(esc)[H\(esc)[2Jhello vim"),
            .feed((2...9).map { "\(esc)[\($0);1H\(esc)[94m~\(esc)[39m" }.joined()),
            .feed("\(esc)[10;1H\(esc)[7m\"notes.txt\" 1L, 10B\(esc)[27m\(esc)[1;1H"),
            .expect(.init(
                lines: ["hello vim", "~", "~", "~", "~", "~", "~", "~", "~", "\"notes.txt\" 1L, 10B"],
                cells: [
                    .init(col: 0, row: 1, text: "~", foreground: .indexed(12)),
                    .init(col: 0, row: 9, text: "\"", style: .inverse),
                ],
                cursor: Position(col: 0, row: 0),
                modes: modes {
                    $0.alternateScreen = true
                    $0.applicationCursor = true
                }
            )),
            .feed("\(esc)[?1l\(esc)>\(esc)[?1049l"),
            .expect(.init(lines: ["$ vim notes.txt", ""], cursor: Position(col: 0, row: 1), modes: Modes())),
        ]
    )

    /// The Kitty keyboard protocol's push/query/pop and bracketed paste's set/query/reset, as a program probing its
    /// terminal does (fish, neovim, Claude Code): the answers reach the program, the modes follow.
    static let kittyKeyboardAndBracketedPaste = Case(
        name: "Kitty keyboard and bracketed paste",
        provenance: "kitty keyboard protocol (CSI > u, CSI ? u, CSI < u); DECSET/DECRQM 2004",
        steps: [
            .feed("\(esc)[>1u\(esc)[?u"),
            .expect(.init(modes: modes { $0.kittyKeyboardFlags = 1 }, inputContains: ["\(esc)[?1u"])),
            .clearInput,
            .feed("\(esc)[?2004h\(esc)[?2004$p"),
            .expect(.init(
                modes: modes {
                    $0.kittyKeyboardFlags = 1
                    $0.bracketedPaste = true
                },
                inputContains: ["\(esc)[?2004;1$y"]
            )),
            .feed("\(esc)[<u\(esc)[?2004l"),
            .expect(.init(modes: Modes())),
        ]
    )

    /// A full-screen program resized mid-run: the grid follows the view, the size reaches the program, its modes and
    /// alternate screen survive (no soft reset), and its redraw for the new size paints.
    static let resizeDuringTUI = Case(
        name: "resize during a TUI",
        provenance: "htop/vim on SIGWINCH: alternate screen + DECCKM kept, full redraw at the new size",
        steps: [
            .feed("shell line\r\n\(esc)[?1049h\(esc)[?1h\(esc)[H\(esc)[2J\(esc)[1mTOP\(esc)[22m\(esc)[10;1Hstatus 40x10"),
            .expect(.init(lines: ["TOP"], modes: modes {
                $0.alternateScreen = true
                $0.applicationCursor = true
            })),
            .resize(cols: 30, rows: 8),
            .expect(.init(
                modes: modes {
                    $0.alternateScreen = true
                    $0.applicationCursor = true
                },
                grid: (30, 8),
                reportedSize: (30, 8)
            )),
            .feed("\(esc)[H\(esc)[2JTOP\(esc)[8;1Hstatus 30x8"),
            .expect(.init(lines: ["TOP", "", "", "", "", "", "", "status 30x8"], cursor: Position(col: 11, row: 7))),
            .feed("\(esc)[?1l\(esc)[?1049l"),
            .expect(.init(lines: ["shell line"], modes: Modes())),
        ]
    )

    /// A terminal shown again repaints from replayed scrollback: the queries in it (DA1, XTVERSION, DECRQM, DSR, window
    /// size, OSC 11) are never answered, the modes it sets stay, and live output afterwards is answered as usual.
    static let replayThenLive = Case(
        name: "replay then live",
        provenance: "a shell + TUI session's scrollback: DA1, XTVERSION, DECRQM 2026, DSR 5/6, XTWINOPS 14/16, OSC 11 query",
        steps: [
            .replay("$ claude\r\n\(esc)[c\(esc)[>0q\(esc)[?2026$p\(esc)[5n\(esc)[6n\(esc)[14t\(esc)[16t\(esc)]11;?\(esc)\\\(esc)[?2004hready"),
            .expect(.init(lines: ["$ claude", "ready"], modes: modes { $0.bracketedPaste = true }, noInput: true)),
            .feed("\r\n\(esc)[c"),
            .expect(.init(lines: ["$ claude", "ready", ""], inputContains: ["\(esc)[?65;"])),
        ]
    )

    /// Wide CJK, an emoji and a combining accent: a wide grapheme takes two cells (the second a continuation), a
    /// combining mark joins its base in one cell.
    static let wideEmojiCombining = Case(
        name: "wide, emoji and combining characters",
        provenance: "UTF-8 output of ls/git with CJK names, an emoji, and NFD text (macOS file names)",
        steps: [
            .feed("a界b👍e\u{301}!"),
            .expect(.init(
                lines: ["a界b👍é!"],
                cells: [
                    .init(col: 0, row: 0, text: "a", width: 1),
                    .init(col: 1, row: 0, text: "界", width: 2),
                    .init(col: 2, row: 0, width: 0),
                    .init(col: 3, row: 0, text: "b", width: 1),
                    .init(col: 4, row: 0, text: "👍", width: 2),
                    .init(col: 5, row: 0, width: 0),
                    .init(col: 6, row: 0, text: "e\u{301}", width: 1),
                    .init(col: 7, row: 0, text: "!", width: 1),
                ],
                cursor: Position(col: 8, row: 0)
            )),
        ]
    )

    /// A live font change under a running TUI (#125): the grid re-flows to the new cell size and reaches the program,
    /// and nothing it set is reset (the DECSTR the engine's own font setter would do).
    static let fontChangeKeepsModes = Case(
        name: "a live font change keeps modes",
        provenance: "vim/htop: alternate screen, DECCKM, bracketed paste, SGR mouse; then the font setting changes",
        steps: [
            .feed("\(esc)[?1049h\(esc)[?1h\(esc)[?2004h\(esc)[?1002h\(esc)[?1006hvim"),
            .font(family: nil, size: 20),
            .expect(.init(
                lines: ["vim"],
                modes: modes {
                    $0.alternateScreen = true
                    $0.applicationCursor = true
                    $0.bracketedPaste = true
                    $0.mouseReporting = .drag
                }
            )),
        ]
    )

    /// The window's appearance changes under a running TUI: the colour answers (OSC 10/11) follow it, a program that
    /// subscribed (`CSI ? 2031 h`) is told, and its modes stay.
    static let themeSwitch = Case(
        name: "a theme switch is reported and keeps modes",
        provenance: "neovim/Claude Code: OSC 10/11 background probe, CSI ? 2031 h color-scheme updates",
        steps: [
            .theme(.light),
            .feed("\(esc)[?1049h\(esc)[?1h\(esc)[?2031h\(esc)]10;?\(esc)\\\(esc)]11;?\(esc)\\"),
            .expect(.init(colorAnswers: .light)),
            .clearInput,
            .theme(.dark),
            .expect(.init(
                modes: modes {
                    $0.alternateScreen = true
                    $0.applicationCursor = true
                    $0.colorSchemeUpdates = true
                },
                inputContains: ["\(esc)[?997;1n"]
            )),
            .clearInput,
            .feed("\(esc)]10;?\(esc)\\\(esc)]11;?\(esc)\\"),
            .expect(.init(colorAnswers: .dark)),
            .clearInput,
            .theme(.light),
            .expect(.init(inputContains: ["\(esc)[?997;2n"])),
        ]
    )
}
