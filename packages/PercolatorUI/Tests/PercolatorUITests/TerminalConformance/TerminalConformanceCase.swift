import Foundation
import Testing
@testable import PercolatorUI

/// One conformance case (#336): steps fed to a renderer through `TerminalRenderer` only, with checkpoints on its
/// `TerminalScreenState` and on what it sent to the program. Engine-neutral: every renderer (the Mac one now, the iOS
/// one) runs the same cases through its `TerminalConformanceDriver` (package tests run on macOS only).
struct TerminalConformanceCase: Sendable, CustomTestStringConvertible {
    let name: String
    /// Where the bytes come from (the program and the sequences it emits): fixtures are synthetic, kept small and
    /// deterministic, never a raw recording (a recording varies by version and may hold private text).
    let provenance: String
    /// The grid the renderer starts at.
    var cols = 40
    var rows = 10
    let steps: [Step]

    var testDescription: String { name }

    enum Step: Sendable {
        /// Live output (`feed`).
        case feed(String)
        /// Replayed scrollback (`feedReplay`): painted, never answered.
        case replay(String)
        /// The view's grid changes (a window resize).
        case resize(cols: Int, rows: Int)
        case font(family: String?, size: Double)
        case theme(TerminalTheme.Scheme)
        /// Forgets what the program was sent so far (the next `expect` reads only what follows).
        case clearInput
        case expect(Expectation)
    }

    /// A checkpoint: only what is set is checked.
    struct Expectation: Sendable {
        /// The first rows' text (trailing blanks trimmed).
        var lines: [String]?
        var cells: [CellCheck] = []
        var cursor: TerminalScreenState.Position?
        var modes: TerminalScreenState.Modes?
        var grid: (cols: Int, rows: Int)?
        /// Each must appear in what the renderer sent to the program since the last `clearInput`.
        var inputContains: [String] = []
        /// The program got OSC 10/11 answers with this scheme's system theme colours (resolved by the runner).
        var colorAnswers: TerminalTheme.Scheme?
        /// Nothing may reach the program (checked over a short window: answers are posted to main).
        var noInput = false
        /// The last size reported through `onResize`.
        var reportedSize: (cols: Int, rows: Int)?
    }

    struct CellCheck: Sendable {
        let col: Int
        let row: Int
        var text: String?
        var width: Int?
        var style: TerminalScreenState.Style?
        var foreground: TerminalScreenState.CellColor?
        var background: TerminalScreenState.CellColor?
    }
}

/// Makes and sizes a renderer of one engine on one platform: the only engine-specific part of the harness.
@MainActor
protocol TerminalConformanceDriver {
    associatedtype Renderer: TerminalRenderer
    func make(cols: Int, rows: Int) -> Renderer
    /// Resizes the view so its grid is `cols`×`rows`, as a window resize does (never the engine's own resize call).
    func resize(_ renderer: Renderer, cols: Int, rows: Int)
}
