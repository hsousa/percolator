#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Scroll cost of a panel with hundreds of rows, tiles or cards (#1654), split by what a row holds: the main thread's CPU
/// per scrolled frame, everything it does until the next one included. `text` is the floor: one-line `Text` rows in the
/// same `List`.
/// Opt-in, timing only: `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorUI --filter PanelScrollBenchmark -Xswiftc -O`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(10)))
struct PanelScrollBenchmark {
    private typealias Marks = PanelActMarksTests

    struct Parts: OptionSet {
        let rawValue: Int
        static let subtitle = Parts(rawValue: 1)
        static let badges = Parts(rawValue: 2)
        static let date = Parts(rawValue: 4)
        static let count = Parts(rawValue: 8)
        static let icon = Parts(rawValue: 16)
        static let actions = Parts(rawValue: 32)
        static let all: Parts = [.subtitle, .badges, .date, .count, .icon, .actions]
    }

    static let count = 400

    /// An issue as the bundled My issues panel prints one: 0 to 5 badges, a date and a count, an icon, three actions.
    static func item(_ index: Int, _ parts: Parts) -> [String: Any] {
        var item: [String: Any] = ["id": "r\(index)", "title": "Issue \(index): the window loses its place when a long download is still running"]
        if parts.contains(.subtitle) { item["subtitle"] = "owner/repository #\(1000 + index) opened by someone" }
        if parts.contains(.badges) {
            let names = ["bug", "area:mac", "needs design", "priority:high", "regression"]
            item["badges"] = (0 ..< index % 6).map { ["text": names[$0], "tint": ["#D73A4A", "#0E8A16", "#5319E7", "#FBCA04", "#1D76DB"][$0]] }
        }
        var accessories: [[String: Any]] = []
        if parts.contains(.count) { accessories.append(["kind": "count", "value": index % 40, "symbol": "bubble.left"]) }
        if parts.contains(.date) { accessories.append(["kind": "date", "value": String(format: "2026-%02d-%02dT10:00:00Z", 1 + index % 12, 1 + index % 28)]) }
        if !accessories.isEmpty { item["accessories"] = accessories }
        if parts.contains(.icon) { item["icon"] = ["symbol": "smallcircle.filled.circle", "role": "success"] }
        if parts.contains(.actions) {
            item["actions"] = ["Open", "Start session", "Copy link"].map { ["title": $0, "symbol": "globe", "action": ["verb": "refresh"]] }
        }
        return item
    }

    private static func tree(_ body: [String: Any]) throws -> PanelTree {
        let data = try JSONSerialization.data(withJSONObject: ["panelAPI": 1, "body": body])
        return try PercolatorJSON.decoder().decode(PanelTree.self, from: data)
    }

    static func list(_ parts: Parts) throws -> PanelTree {
        let sections = (0 ..< 4).map { section in
            ["id": "s\(section)", "title": "Section \(section)",
             "rows": (0 ..< count / 4).map { item(section * count / 4 + $0, parts) }] as [String: Any]
        }
        return try tree(["kind": "list", "selection": "single", "sections": sections])
    }

    /// The same issues in columns (#1567).
    static func table() throws -> PanelTree {
        let columns: [[String: Any]] = [("status", "Status"), ("labels", "Labels"), ("updated", "Updated"), ("comments", "Comments"), ("session", "Session")]
            .map { ["id": $0.0, "title": $0.1, "sortable": true] }
        let sections = (0 ..< 4).map { section in
            ["id": "s\(section)", "title": "Section \(section)", "rows": (0 ..< count / 4).map { tableRow(section * count / 4 + $0) }] as [String: Any]
        }
        return try tree(["kind": "table", "id": "t", "columns": columns, "selection": "single", "sections": sections])
    }

    static func tableRow(_ index: Int) -> [String: Any] {
        var row = item(index, .all)
        let accessories = row["accessories"] as? [[String: Any]] ?? []
        row["cells"] = [
            "status": ["badges": [["text": "In progress", "tint": "#9A6700"]]], "labels": ["badges": row["badges"] ?? []],
            "comments": ["value": accessories[0]], "updated": ["value": accessories[1]],
            "session": ["action": ["title": "Start", "action": ["verb": "refresh"]]],
        ] as [String: Any]
        for key in ["badges", "accessories"] { row[key] = nil }
        row["subtitle"] = "#\(1000 + index)"
        return row
    }

    static func grid() throws -> PanelTree { try tree(["kind": "grid", "tiles": (0 ..< count).map { item($0, .all) }]) }

    static func board() throws -> PanelTree {
        let columns = (0 ..< 4).map { column in
            ["id": "c\(column)", "title": "Column \(column)",
             "cards": (0 ..< count / 4).map { item(column * count / 4 + $0, .all) }] as [String: Any]
        }
        return try tree(["kind": "board", "columns": columns])
    }

    /// A detail's section (#1661): `count` entries as comments (Markdown with a list and a code block) or as a run's steps.
    static func detail(comments: Bool, count: Int) throws -> PanelTree {
        let entries = (0 ..< count).map { index -> [String: Any] in
            var entry: [String: Any] = ["id": "e\(index)", "title": "someone\(index)", "date": "2026-12-05T12:00:00Z"]
            entry["badges"] = [["text": "Approved", "role": "success"]]
            if comments {
                entry["markdown"] = true
                entry["text"] = "Comment \(index): the window **loses its place** when `reload()` runs.\n\n- one\n- two\n\n```swift\nlet offset = \(index)\nrestore(offset)\n```\n\n"
                    + String(repeating: "It happens with a long download still running. ", count: 6)
            } else {
                entry["icon"] = ["symbol": "checkmark.circle", "role": "success"]
            }
            return entry
        }
        return try tree(["kind": "detail", "title": "Issue", "text": "Body", "sections": [["id": "s", "title": "Section", "entries": entries]]])
    }

    private typealias Result = (show: Double, rows: Double, frames: DiffScrollBenchmark.Frames, instructions: Double, still: Double)

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews(in:))
    }

    /// Instructions this process retired, in millions: unlike CPU time, the same on a busy Mac or an efficiency core.
    static func instructions() -> Double {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return Double(info.ri_instructions) / 1_000_000
    }

    static func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }

    /// Milliseconds of main-thread CPU to show the content, then per frame of `step` points. `sideways`: to and fro over its columns.
    private func measure(_ content: some View, width: CGFloat, height: CGFloat = 800, step: CGFloat = 20, frames: Int = 500, sideways: Bool = false) async throws -> Result {
        // As the app's main thread: at a test runner's own priority it lands on an efficiency core now and then.
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let window = TestWindow(width: width, height: height)
        let start = Self.cpu()
        let host = NSHostingView(rootView: content.frame(width: width, height: height))
        window.contentView = host
        window.show()
        defer { window.close() }
        for _ in 0 ..< 10 {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            await runMainLoop(for: 0.05)
        }
        let show = Self.cpu() - start
        let scrollView = try #require(scrollViews(in: host).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        #expect((scrollView.documentView?.frame.height ?? 0) > 5000)
        let scrolled = sideways ? try #require(scrollView.enclosingScrollView) : scrollView
        let past = (scrolled.documentView?.frame.width ?? 0) - scrolled.contentView.bounds.width
        #expect(!sideways || past > 100)
        var measured = DiffScrollBenchmark.Frames()
        let top = scrollView.contentView.bounds.origin.y
        let instructions = Self.instructions()
        var perFrame: [Double] = []
        for frame in 1 ... frames {
            let start = Self.cpu(), before = Self.instructions()
            let moved = CGFloat(frame) * step
            let turned = past - abs(moved.truncatingRemainder(dividingBy: max(1, past * 2)) - past)
            scrolled.contentView.scroll(to: sideways ? NSPoint(x: turned, y: 0) : NSPoint(x: 0, y: top + moved))
            scrolled.reflectScrolledClipView(scrolled.contentView)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            await runMainLoop(for: 0.004)
            measured.times.append(Self.cpu() - start)
            perFrame.append(Self.instructions() - before)
        }
        // Rows (tiles, cards) that came into view, were they all in one column.
        let length = scrollView.documentView?.frame.height ?? 1
        return (show, CGFloat(frames) * step / length * CGFloat(Self.count), measured, Self.instructions() - instructions, perFrame.sorted()[perFrame.count / 2])
    }

    private func measure(_ tree: PanelTree, width: CGFloat, sideways: Bool = false) async throws -> Result {
        var view = PanelView(sessionID: Marks.session, tabID: Marks.tab)
        view.tree = tree
        let model = PanelTabModel(key: PanelTabKey(session: Marks.session, tab: Marks.tab), source: Marks.Source(view))
        model.start()
        _ = await waitUntil { model.view != nil }
        let result = try await measure(PanelTabView(model: model, onRemove: nil), width: width, sideways: sideways)
        await model.stop()
        return result
    }

    private func report(_ name: String, _ result: Result) {
        print("PanelScrollBenchmark \(name): show \(Int(result.show)) ms, "
            + "\((result.frames.times.reduce(0, +) / result.rows).formatted(.number.precision(.fractionLength(2)))) ms/row, "
            + "\((result.instructions / result.rows).formatted(.number.precision(.fractionLength(2)))) M instructions/row, median frame \(result.still.formatted(.number.precision(.fractionLength(2)))) M, \(result.frames.summary)")
    }

    /// `PERCOLATOR_BENCHMARK_ONLY=board`: that one alone, four times (to sample the process meanwhile).
    private static let only = ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK_ONLY"]

    private func rounds(_ cases: [(name: String, run: () async throws -> Result)]) async throws {
        let cases = cases.filter { Self.only == nil || $0.name == Self.only }
        for round in 0 ..< (Self.only == nil ? 3 : 4) {
            for one in cases { report("\(round) \(one.name)", try await one.run()) }
        }
    }

    @Test func scrollingAList() async throws {
        if Self.only == nil { _ = try await measure(Self.list(.all), width: 640) }  // warm up
        let text = List(0 ..< Self.count, id: \.self) { Text("Issue \($0): the window loses its place").lineLimit(1) }.listStyle(.inset)
        let parts: [(String, Parts)] = [
            ("title", []), ("all-subtitle", .all.subtracting(.subtitle)), ("all-badges", .all.subtracting(.badges)),
            ("all-date", .all.subtracting(.date)), ("all-count", .all.subtracting(.count)),
            ("all-icon", .all.subtracting(.icon)), ("all-actions", .all.subtracting(.actions)), ("all", .all),
        ]
        try await rounds([("text", { try await measure(text, width: 640) })]
            + parts.map { name, parts in (name, { try await measure(Self.list(parts), width: 640) }) }
            + [("narrow", { try await measure(Self.list(.all), width: 360) })])
    }

    /// `list`: the same rows, to compare with.
    @Test func scrollingATable() async throws {
        if Self.only == nil { _ = try await measure(Self.table(), width: 1000) }  // warm up
        try await rounds([
            ("list", { try await measure(Self.list(.all), width: 1000) }), ("table", { try await measure(Self.table(), width: 1000) }),
            ("table-narrow", { try await measure(Self.table(), width: 560) }),
            ("table-sideways", { try await measure(Self.table(), width: 560, sideways: true) }),
        ])
    }

    /// The per-row numbers count 400 entries: read the per-frame ones.
    @Test func scrollingADetailsSections() async throws {
        try await rounds([
            ("comments", { try await measure(Self.detail(comments: true, count: 30), width: 640) }),
            ("steps", { try await measure(Self.detail(comments: false, count: 400), width: 640) }),
        ])
    }

    @Test func scrollingAGridAndABoard() async throws {
        try await rounds([
            ("grid", { try await measure(Self.grid(), width: 1000) }), ("board", { try await measure(Self.board(), width: 1000) }),
        ])
    }
}
#endif
