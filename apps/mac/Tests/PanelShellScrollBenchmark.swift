import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import Percolator_Dev

/// Scroll cost of a panel in the whole window (#1673): sidebar, tab bars, region cards, a resting pointer over the
/// panel. What `PanelScrollBenchmark` (PercolatorUI) misses is the window's own work per scrolled frame.
/// Opt-in, timing only, off-screen (works on a locked Mac; frames/s need the app on screen): `docs/internals/perf.md`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(10)))
struct PanelShellScrollBenchmark {
    typealias F = HostScopeFixtures
    nonisolated static let host = HostID(rawValue: "h")
    static let tab = PanelTabID(host: host, local: "pn")

    /// A daemon with a panel in the first session's only tab.
    final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let sink: AsyncStream<SequencedEvent>.Continuation
        let view: PanelView

        init(sessions: [Session], view: PanelView) {
            self.view = view
            let project = Project(id: sessions[0].projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: PanelShellScrollBenchmark.host,
                snapshot: Snapshot(projects: [project], sessions: sessions), seq: 0)
            (events, sink) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func request(_ request: Request) async throws -> Response {
            if case .panelView = request { return .panelView(view) }
            return .accepted
        }
        func close() async { sink.finish() }
    }

    struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    static func sessions() -> [Session] {
        (0 ..< 30).map { index in
            let agent = AgentID(host: host, local: "a\(index)")
            var session = Session(
                id: SessionID(host: host, local: "s\(index)"), projectID: ProjectID(host: host, local: "p"), name: "Session \(index)",
                workspace: .root, status: .idle, agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
                createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
            if index == 0 {
                session.panelTabs = [PanelTab(id: tab, panel: "my-issues")]
                session.layout = SessionLayout(main: [.panel(tab), .agent(agent)], bottom: [.diff], bottomCollapsed: true)
            }
            return session
        }
    }

    private static let count = 400

    /// As `PanelScrollBenchmark.item`: 0 to 5 badges, a date and a count, an icon, three actions.
    private static func item(_ index: Int) -> [String: Any] {
        let names = ["bug", "area:mac", "needs design", "priority:high", "regression"]
        let tints = ["#D73A4A", "#0E8A16", "#5319E7", "#FBCA04", "#1D76DB"]
        return [
            "id": "r\(index)", "title": "Issue \(index): the window loses its place when a long download is still running",
            "subtitle": "owner/repository #\(1000 + index) opened by someone",
            "badges": (0 ..< index % 6).map { ["text": names[$0], "tint": tints[$0]] },
            "accessories": [
                ["kind": "count", "value": index % 40, "symbol": "bubble.left"],
                ["kind": "date", "value": String(format: "2026-%02d-%02dT10:00:00Z", 1 + index % 12, 1 + index % 28)],
            ],
            "icon": ["symbol": "smallcircle.filled.circle", "role": "success"],
            "actions": ["Open", "Start session", "Copy link"].map { ["title": $0, "symbol": "globe", "action": ["verb": "refresh"]] },
        ]
    }

    private static func body(_ kind: String) -> [String: Any] {
        func quarter(_ part: Int) -> [[String: Any]] { (0 ..< count / 4).map { item(part * count / 4 + $0) } }
        return switch kind {
        case "list":
            ["kind": "list", "selection": "single", "sections": (0 ..< 4).map { ["id": "s\($0)", "title": "Section \($0)", "rows": quarter($0)] }]
        case "board":
            ["kind": "board", "columns": (0 ..< 4).map { ["id": "c\($0)", "title": "Column \($0)", "cards": quarter($0)] }]
        default: ["kind": "grid", "tiles": (0 ..< count).map(item)]
        }
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews(in:))
    }

    private static func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }

    /// Instructions this process retired, in millions: unlike CPU time, the same on a busy Mac or an efficiency core.
    private static func instructions() -> Double {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return Double(info.ri_instructions) / 1_000_000
    }

    private func measure(_ kind: String, round: Int) async throws {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let data = try JSONSerialization.data(withJSONObject: ["panelAPI": 1, "body": Self.body(kind)])
        let sessions = Self.sessions()
        var view = PanelView(sessionID: sessions[0].id, tabID: Self.tab)
        view.tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: data)
        let app = AppModel(options: F.options(), hosts: F.hosts(local: Connector(link: Link(sessions: sessions, view: view))))
        app.hosts.startAll()
        #expect(await F.eventually { app.store.session(sessions[0].id) != nil })
        app.openMainWindow = {}
        app.openInNewWindow(host: .local, session: sessions[0].id)
        let window = TestWindow(size: NSSize(width: 1720, height: 1050), styleMask: [.titled, .resizable, .fullSizeContentView])
        let content = NSHostingView(rootView: RootView().environment(app))
        window.contentView = content
        window.showKey()
        var found: NSScrollView?
        #expect(await F.eventually {
            content.layoutSubtreeIfNeeded()
            found = scrollViews(in: content).first { $0.frame.width > 300 && ($0.documentView?.frame.height ?? 0) > 5000 }
            return found != nil
        })
        let scrollView = try #require(found)
        await runLoop(1)
        // The pointer rests over the panel.
        let point = scrollView.convert(NSPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), to: nil)
        if let moved = NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
            window.sendEvent(moved)
        }
        var times: [Double] = []
        let top = scrollView.contentView.bounds.origin.y
        let before = Self.instructions()
        for frame in 1 ... 400 {
            let start = Self.cpu()
            // Not a wheel event: SwiftUI's ScrollView takes none in a window that is off screen.
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: top + CGFloat(frame) * 21))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            window.layoutIfNeeded()
            window.displayIfNeeded()
            await runLoop(0.004)
            times.append(Self.cpu() - start)
        }
        let instructions = (Self.instructions() - before) / Double(times.count)
        let distance = scrollView.contentView.bounds.origin.y - top
        #expect(distance > 1000)
        let sorted = times.sorted()
        func text(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "en_US_POSIX"))) }
        print("PanelShellScrollBenchmark \(round) \(kind) \(Int(scrollView.frame.width))x\(Int(scrollView.frame.height)): "
            + "\(text(instructions)) M instructions/frame, cpu mean \(text(times.reduce(0, +) / Double(times.count))) ms, "
            + "p50 \(text(sorted[sorted.count / 2])), p95 \(text(sorted[sorted.count * 95 / 100])), scrolled \(Int(distance)) pt")
        window.orderOut(nil)
        window.contentView = nil
        await app.hosts.stopAll()
    }

    private func runLoop(_ seconds: TimeInterval) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { continuation.resume() }
        }
    }

    /// `PERCOLATOR_BENCHMARK_ONLY=board`: that one alone.
    @Test func scrollingInTheWindow() async throws {
        let only = ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK_ONLY"]
        for round in 0 ..< 3 {
            for kind in ["list", "grid", "board"] where only == nil || only == kind { try await measure(kind, round: round) }
        }
    }
}
