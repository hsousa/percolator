#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Cost of dragging a region's handle beside a panel (#1676): the main thread's work per step of 4 pt, off-screen.
/// Opt-in, timing only: `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorUI --filter PanelResizeBenchmark -Xswiftc -O`.
/// `PERCOLATOR_BENCHMARK_ONLY=list`: that one alone.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(10)))
struct PanelResizeBenchmark {
    private typealias Marks = PanelActMarksTests

    private static let steps = 80

    /// Every row or card has a detail, so a selected one opens it.
    private static func tree(_ kind: String) throws -> PanelTree {
        let items = (0 ..< 100).map { index in
            (kind == "table" ? PanelScrollBenchmark.tableRow(index) : PanelScrollBenchmark.item(index, .all)).merging(["detail": ["kind": "detail", "title": "Issue \(index)", "text": "Body"]]) { $1 }
        }
        let body: [String: Any] = kind == "list"
            ? ["kind": "list", "selection": "single", "sections": [["id": "s", "title": "Section", "rows": items]]]
            : ["kind": "board", "columns": (0 ..< 4).map { ["id": "c\($0)", "title": "Column \($0)", "cards": Array(items[$0 * 25 ..< ($0 + 1) * 25])] }]
        let columns = ["status", "labels", "updated", "comments", "session"].map { ["id": $0, "title": $0.capitalized] }
        let table: [String: Any] = ["kind": "table", "id": "t", "columns": columns, "selection": "single", "sections": [["id": "s", "title": "Section", "rows": items]]]
        let data = try JSONSerialization.data(withJSONObject: ["panelAPI": 1, "body": kind == "table" ? table : body])
        return try PercolatorJSON.decoder().decode(PanelTree.self, from: data)
    }

    private func measure(_ name: String, _ kind: String, detail: Bool, from width: CGFloat, round: Int) async throws {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        var view = PanelView(sessionID: Marks.session, tabID: Marks.tab)
        view.tree = try Self.tree(kind)
        let model = PanelTabModel(key: PanelTabKey(session: Marks.session, tab: Marks.tab), source: Marks.Source(view))
        model.start()
        _ = await waitUntil { model.view != nil }
        if detail { model.select(["r2"]) }
        let window = TestWindow(width: width, height: 800)
        let host = NSHostingView(rootView: PanelTabView(model: model, onRemove: nil))
        // Its own size: the window never follows the panel.
        host.sizingOptions = []
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 800))
        host.frame = container.bounds
        container.addSubview(host)
        window.contentView = container
        window.show()
        await runMainLoop(for: 0.8)
        var times: [Double] = [], work: [Double] = []
        for step in 1 ... Self.steps {
            // Narrower, then back.
            let moved = CGFloat(step <= Self.steps / 2 ? step : Self.steps - step) * 4
            let start = PanelScrollBenchmark.cpu(), before = PanelScrollBenchmark.instructions()
            host.setFrameSize(NSSize(width: width - moved, height: 800))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            await runMainLoop(for: 0.004)
            times.append(PanelScrollBenchmark.cpu() - start)
            work.append(PanelScrollBenchmark.instructions() - before)
        }
        #expect(host.frame.width == width)
        window.close()
        await model.stop()
        times.sort()
        work.sort()
        func text(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "en_US_POSIX"))) }
        print("PanelResizeBenchmark \(round) \(name) \(Int(width)): median \(text(work[work.count / 2])) M instructions/step, "
            + "cpu p50 \(text(times[times.count / 2])) ms, p95 \(text(times[times.count * 95 / 100])), max \(text(times.last ?? 0))")
    }

    @Test func resizing() async throws {
        let only = ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK_ONLY"]
        // From 900 pt the list keeps room for a detail, itself 480 pt wide from 1200 up; `narrow` is stacked rows.
        let cases: [(name: String, kind: String, detail: Bool, width: CGFloat)] = [
            ("list", "list", false, 800), ("list-wide", "list", false, 1400), ("list-detail", "list", true, 1400), ("narrow", "list", false, 410),
            ("table", "table", false, 1400), ("table-cut", "table", false, 1000), ("table-narrow", "table", false, 560), ("table-detail", "table", true, 1200),
            ("board", "board", false, 1200), ("board-detail", "board", true, 1200),
        ]
        // Instructions vary by 1 % from run to run; alone, long enough to sample the process.
        for round in 0 ..< (only == nil ? 1 : 4) {
            for one in cases where only == nil || only == one.name {
                try await measure(one.name, one.kind, detail: one.detail, from: one.width, round: round)
            }
        }
    }
}
#endif
