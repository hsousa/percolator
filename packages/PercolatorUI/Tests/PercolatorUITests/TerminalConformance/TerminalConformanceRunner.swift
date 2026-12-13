import Foundation
import Testing
@testable import PercolatorUI

/// Runs a `TerminalConformanceCase` against one driver's renderer, recording an issue per failed check.
@MainActor
enum TerminalConformanceRunner {
    static func run<Driver: TerminalConformanceDriver>(_ testCase: TerminalConformanceCase, with driver: Driver) async {
        let renderer = driver.make(cols: testCase.cols, rows: testCase.rows)
        let grid = renderer.gridSize
        #expect(grid.cols == testCase.cols && grid.rows == testCase.rows, "the driver made \(grid.cols)x\(grid.rows)")
        var input = ""
        var reported: (cols: Int, rows: Int)?
        renderer.onInput = { input += String(decoding: $0, as: UTF8.self) }
        renderer.onResize = { reported = ($0, $1) }
        for (index, step) in testCase.steps.enumerated() {
            switch step {
            case .feed(let text): renderer.feed(Data(text.utf8))
            case .replay(let text): renderer.feedReplay(Data(text.utf8))
            case .resize(let cols, let rows):
                await renderer.drained()
                driver.resize(renderer, cols: cols, rows: rows)
            case .font(let family, let size):
                await renderer.drained()
                renderer.apply(fontFamily: family, size: size)
            case .theme(let scheme):
                await renderer.drained()
                renderer.apply(theme: .system(scheme))
            case .clearInput:
                await renderer.drained()
                await settle()
                input = ""
            case .expect(let expected):
                await renderer.drained()
                await check(expected, renderer: renderer, input: { input }, reported: reported, at: "\(testCase.name) step \(index)")
            }
        }
    }

    /// Lets answers the parse posted to main arrive (a short window: the sanctioned wall-clock wait).
    private static func settle() async {
        _ = await staysFalse(for: .milliseconds(50)) { false }
    }

    private static func check<Renderer: TerminalRenderer>(
        _ expected: TerminalConformanceCase.Expectation, renderer: Renderer, input: () -> String,
        reported: (cols: Int, rows: Int)?, at place: String
    ) async {
        let screen = renderer.screen()
        if let lines = expected.lines {
            #expect(Array(screen.lines.prefix(lines.count)) == lines, "\(place): lines")
        }
        for cell in expected.cells {
            let actual = screen.cell(col: cell.col, row: cell.row)
            #expect(actual != nil, "\(place): no cell \(cell.col),\(cell.row)")
            if let text = cell.text { #expect(actual?.text == text, "\(place): text at \(cell.col),\(cell.row)") }
            if let width = cell.width { #expect(actual?.width == width, "\(place): width at \(cell.col),\(cell.row)") }
            if let style = cell.style { #expect(actual?.style == style, "\(place): style at \(cell.col),\(cell.row)") }
            if let fg = cell.foreground { #expect(actual?.foreground == fg, "\(place): foreground at \(cell.col),\(cell.row)") }
            if let bg = cell.background { #expect(actual?.background == bg, "\(place): background at \(cell.col),\(cell.row)") }
        }
        if let cursor = expected.cursor { #expect(screen.cursor == cursor, "\(place): cursor") }
        if let modes = expected.modes { #expect(screen.modes == modes, "\(place): modes") }
        if let grid = expected.grid {
            #expect(screen.cols == grid.cols && screen.rows == grid.rows, "\(place): grid \(screen.cols)x\(screen.rows)")
        }
        if let size = expected.reportedSize {
            #expect(reported?.cols == size.cols && reported?.rows == size.rows, "\(place): reported size \(String(describing: reported))")
        }
        var answers = expected.inputContains
        if let scheme = expected.colorAnswers {
            let theme = TerminalTheme.system(scheme)
            answers += ["10;\(theme.foreground.xcolor)", "11;\(theme.background.xcolor)"]
        }
        if !answers.isEmpty {
            _ = await waitFor { answers.allSatisfy { input().contains($0) } }
            for answer in answers {
                #expect(input().contains(answer), "\(place): \(answer.debugDescription) in \(input().debugDescription)")
            }
        }
        if expected.noInput {
            #expect(await staysFalse(for: .milliseconds(100)) { !input().isEmpty }, "\(place): sent \(input().debugDescription)")
        }
    }
}
