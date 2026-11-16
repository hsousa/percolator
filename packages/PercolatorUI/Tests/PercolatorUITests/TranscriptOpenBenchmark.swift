import AppKit
import Foundation
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Time to open a transcript: to its first settled draw (the scroll position and content height held still) for the
/// app-shaped conversation and the long table-heavy one; what the first frames cost by stage for short and long
/// coding-agent conversations (#456); one hosted row's measurement by kind (#376).
/// Opt-in, timing only: `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorUI --filter TranscriptOpenBenchmark`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(5)))
struct TranscriptOpenBenchmark {
    static func lines(_ count: Int, _ prefix: String) -> String {
        (0 ..< count).map { "\(prefix) line \($0): let value = compute(\($0)) // some trailing words" }.joined(separator: "\n")
    }

    /// One turn shaped like a coding agent's: a prompt, a reply, Read/Edit/Bash/Write calls with realistic payloads.
    static func turn(_ index: Int) -> [TranscriptRow] {
        let read = ToolResult(toolUseID: "read-\(index)", content: lines(400, "read"), isError: false, truncated: false)
        let bash = ToolResult(toolUseID: "bash-\(index)", content: lines(120, "out"), isError: false, truncated: false)
        let edit = ToolResult(toolUseID: "edit-\(index)", content: "The file has been updated.", isError: false, truncated: false)
        return [
            .prompt(UserMessage(id: "prompt-\(index)", text: "Prompt \(index): please fix the thing and explain why.", parentToolUseID: nil)),
            .text(id: "lead-\(index)#0", text: "I'll look at the file first.", isStreaming: false),
            .tool(ToolRow(id: "read-\(index)", name: "Read", input: .object(["file_path": .string("/src/file\(index).swift")]), result: read, children: [])),
            .tool(ToolRow(id: "edit-\(index)", name: "Edit", input: .object([
                "file_path": .string("/src/file\(index).swift"),
                "old_string": .string(lines(60, "old")), "new_string": .string(lines(70, "new")),
            ]), result: edit, children: [])),
            .tool(ToolRow(id: "write-\(index)", name: "Write", input: .object([
                "file_path": .string("/src/new\(index).swift"), "content": .string(lines(300, "write")),
            ]), result: edit, children: [])),
            .tool(ToolRow(id: "bash-\(index)", name: "Bash", input: .object(["command": .string("swift test")]), result: bash, children: [])),
            .text(id: "reply-\(index)#0", text: TranscriptRenderTests.paragraph(index) + "\n```swift\n" + lines(30, "code") + "\n```\n"
                + String(repeating: "A longer explanation sentence with `code` and **bold**. ", count: 20), isStreaming: false, sentAt: Date()),
            .turn(id: "turn-\(index)", TurnResult(isError: false, subtype: "success", text: nil, durationMs: 1000, costUSD: 0.01), limit: nil),
        ]
    }

    static func rows(turns: Int) -> [TranscriptRow] { (0 ..< turns).flatMap(turn) }

    static func ms(_ work: () -> Void) -> Double {
        let start = ContinuousClock.now
        work()
        return (ContinuousClock.now - start) / .milliseconds(1)
    }

    func report(turns: Int) {
        let rows = Self.rows(turns: turns)
        var items: [TranscriptItem] = []
        let itemsMS = Self.ms { items = TranscriptItem.items(rows: rows, showsLoadEarlier: true) }
        let versionMS = Self.ms { _ = items.map(\.contentVersion) }
        let estimateMS = Self.ms { for item in items { _ = RowHeightEstimator.height(for: item, width: 764) } }
        let host = NSHostingView(rootView: TranscriptView(rows: rows, isTurnActive: false, retry: {}).frame(width: 764, height: 700))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 764, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.close() }
        let firstMS = Self.ms {
            window.contentView = host
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        let nextMS = Self.ms {
            RunLoop.main.run(until: Date())
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        let counters = (TranscriptRenderTests.Probe.find(NSTableView.self, in: host) as? TranscriptTableView)?.coordinator?.counters
        print("TranscriptOpenBenchmark \(rows.count) rows: items \(Int(itemsMS)) ms, versions \(Int(versionMS)) ms, "
            + "estimates \(Int(estimateMS)) ms, first frame \(Int(firstMS)) ms, next turn \(Int(nextMS)) ms, "
            + "measurements \(counters?.measurements ?? -1), cells made \(counters?.cellsMade ?? -1)")
    }

    /// One row measured off the table, by kind: what each hosted row costs (input to the Markdown library choice, #376).
    @Test func measuringOneRowByKind() {
        let coordinator = TranscriptTableCoordinator()
        let turn = Self.turn(0)
        let kinds: [(String, TranscriptRow)] = [
            ("prompt", turn[0]), ("short reply", turn[1]), ("read (collapsed)", turn[2]), ("edit (expanded)", turn[3]),
            ("write (expanded)", turn[4]), ("bash", turn[5]), ("markdown + code", turn[6]), ("turn footer", turn[7]),
            ("table report", .text(id: "table", text: TranscriptScrollBenchmark.contextMessage(tables: true), isStreaming: false)),
        ]
        _ = coordinator.measuredHeight(of: turn[6], width: 764)  // warm up
        for (name, row) in kinds {
            let times = (0 ..< 5).map { _ in Self.ms { _ = coordinator.measuredHeight(of: row, width: 764) } }.sorted()
            let estimates = (0 ..< 5).map { _ in Self.ms { _ = RowHeightEstimator.height(for: .row(row), width: 764) } }.sorted()
            print("TranscriptOpenBenchmark measure \(name): median \(times[2].formatted(.number.precision(.fractionLength(1)))) ms, "
                + "estimate \(estimates[2].formatted(.number.precision(.fractionLength(2)))) ms")
        }
    }

    /// Seconds until the first pass of a run of `stablePasses` passes with the same geometry.
    func secondsToSettle(_ rows: [TranscriptRow], hasMore: Bool) -> Double {
        let start = ContinuousClock.now
        let host = NSHostingView(rootView: TranscriptView(rows: rows, isTurnActive: false, retry: {}, hasMore: hasMore, loadOlder: { false })
            .frame(width: 764, height: 502))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 764, height: 502), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        let stablePasses = 3
        var last: [CGFloat] = []
        var stable = 0
        var settledAt = ContinuousClock.now
        for _ in 0 ..< 400 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            // The end of the pass: everything up to this frame's draw counts.
            let now = ContinuousClock.now
            let scrollView = TranscriptRenderTests.Probe.find(NSScrollView.self, in: host)
            let visible = scrollView?.documentVisibleRect ?? .zero
            let geometry = [visible.minY, visible.height, scrollView?.documentView?.frame.height ?? 0]
            if geometry == last {
                stable += 1
            } else {
                stable = 0
                settledAt = now
            }
            last = geometry
            if stable >= stablePasses { break }
        }
        return (settledAt - start) / .seconds(1)
    }

    @Test func openingLargeConversations() {
        _ = secondsToSettle(TranscriptRenderTests.appShapedRows(), hasMore: true)  // warm up
        let appShaped = secondsToSettle(TranscriptRenderTests.appShapedRows(), hasMore: true)
        let long = secondsToSettle(TranscriptRenderTests.longRows(), hasMore: true)
        print("TranscriptOpenBenchmark: app-shaped 167 rows \(appShaped.formatted(.number.precision(.fractionLength(3)))) s, "
            + "240 rows with 24 tables \(long.formatted(.number.precision(.fractionLength(3)))) s")
    }

    /// A session switch over row layouts (ADR 0014, #733): a fresh table in a window, laid out, drawn and committed: main
    /// thread to that first frame, cold (empty store: rows wait at placeholder heights while they lay out off main) and
    /// warm (the agent's store already holds every layout: no layout, no estimate). Cold also reports when the last
    /// layout landed. Rows the layout core leaves (tools, prompts, code, tables until #735-#737) are hosted and measured
    /// as before, warm in the first frame. Spike #731 measured 348 ms (SwiftUI cells) vs 9.7 ms warm on LargeTranscript's newest 167 rows.
    func switchMS(_ rows: [TranscriptRow], stores: TranscriptLayoutStores) async -> (first: Double, landed: Double) {
        let model = TranscriptRenderTests.Model(rows, hasMore: true)
        model.layouts = TranscriptLayoutSource(stores: stores, agent: AgentID(host: HostID(rawValue: "h"), local: "bench"))
        let host = NSHostingView(rootView: TranscriptRenderTests.Harness(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 764, height: 502), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.close() }
        let start = ContinuousClock.now
        let first = Self.ms {
            window.contentView = host
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
        }
        let coordinator = (TranscriptRenderTests.Probe.find(NSTableView.self, in: host) as? TranscriptTableView)?.coordinator
        while coordinator.map({ !$0.layoutStore.isIdle || $0.hasPendingLandings }) ?? false {
            await runMainLoop(for: 0.002)
        }
        return (first, (ContinuousClock.now - start) / .milliseconds(1))
    }

    @Test func switchingOverRowLayouts() async {
        for (name, rows) in [("app-shaped 167 rows", TranscriptRenderTests.appShapedRows()), ("240 rows, 24 tables", TranscriptRenderTests.longRows()),
                             ("100 turns", Self.rows(turns: 100)),
                             // Every row custom drawn today (#733): the drawn path alone, no hosted row.
                             ("167 prose rows", TranscriptDrawnRowsTests.proseRows(167))] {
            _ = await switchMS(rows, stores: TranscriptLayoutStores())  // warm up (code, fonts, Markdown parses)
            var cold: [(first: Double, landed: Double)] = [], warm: [Double] = []
            for _ in 0 ..< 3 {
                let stores = TranscriptLayoutStores()
                cold.append(await switchMS(rows, stores: stores))
                warm.append(await switchMS(rows, stores: stores).first)
            }
            func median(_ values: [Double]) -> String { values.sorted()[values.count / 2].formatted(.number.precision(.fractionLength(1))) }
            print("TranscriptOpenBenchmark switch \(name): first frame cold \(median(cold.map(\.first))) ms "
                + "(all landed \(median(cold.map(\.landed))) ms), warm \(median(warm)) ms")
        }
    }

    @Test func openingShortAndLongTranscripts() {
        report(turns: 2)  // warm up
        report(turns: 2)
        report(turns: 25)
        report(turns: 100)
    }
}
