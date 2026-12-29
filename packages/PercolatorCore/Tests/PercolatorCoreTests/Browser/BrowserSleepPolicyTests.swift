import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The rules of sleeping tabs (#1666, ADR 0070), and what a saved page loads.
@Suite(.timeLimit(.minutes(1))) struct BrowserSleepPolicyTests {
    typealias Policy = BrowserSleepPolicy

    static func candidate(_ id: String, _ hidden: Duration, local: Bool = false) -> Policy.Candidate {
        Policy.Candidate(id: BrowserTabID(host: HostID(rawValue: "h"), local: id), hiddenFor: hidden, isLocal: local)
    }

    @Test(arguments: [
        (Policy.Reason.tabs, Duration.seconds(5)), (.pressure, .seconds(60)), (.memory, .seconds(300)), (.idle, .seconds(86400)),
    ])
    func eachReasonNeedsItsHiddenTime(reason: Policy.Reason, minimum: Duration) {
        #expect(Policy.maySleep(Self.candidate("a", minimum), for: reason))
        #expect(!Policy.maySleep(Self.candidate("a", minimum - .milliseconds(1)), for: reason))
        #expect(Policy.maySleep(Self.candidate("a", .seconds(99999), local: true), for: reason) == (reason == .pressure))
    }

    /// #1675: 1/8 of the Mac's memory, 2 to 8 GB.
    @Test(arguments: [(8, 2), (16, 2), (24, 3), (32, 4), (48, 6), (64, 8), (128, 8)] as [(UInt64, Int)])
    func automaticMemoryLimitFollowsTheMac(gigabytes: UInt64, limit: Int) {
        #expect(Policy.automaticMemoryLimitGB(physicalMemory: gigabytes << 30) == limit)
        #expect(Policy.memoryBudget(limitGB: nil, physicalMemory: gigabytes << 30) == UInt64(limit) << 30)
    }

    @Test func aConfiguredMemoryLimitWinsAndZeroIsNone() {
        #expect(Policy.memoryBudget(limitGB: 16, physicalMemory: 8 << 30) == 16 << 30)
        #expect(Policy.memoryBudget(limitGB: 0, physicalMemory: 64 << 30) == nil)
    }

    @Test func theLeastRecentlyViewedGoesFirst() {
        let all = [Self.candidate("new", .seconds(1)), Self.candidate("b", .seconds(20)), Self.candidate("old", .seconds(90)), Self.candidate("a", .seconds(20))]
        #expect(Policy.order(all, for: .tabs).map(\.local) == ["old", "a", "b"])
    }

    @Test(arguments: [
        ("http://localhost:3000/a", true), ("http://app.localhost/", true), ("http://127.0.0.1:8080", true), ("http://127.1.2.3/", true),
        ("http://[::1]:5173/", true), ("http://0.0.0.0:4000/", true), ("https://example.com/localhost", false),
        ("http://192.168.1.5/", false), ("file:///tmp/a.html", false), ("", false), ("https://localhost.example.com/", false),
    ])
    func localPages(url: String, isLocal: Bool) { #expect(Policy.isLocalPage(url) == isLocal) }

    @Test func theSamePageKeepsItsHistoryAndANewOneDropsForward() {
        let page = BrowserPageHistory(url: "https://b/", back: #"["https://a/","A"]"#, forward: #"["https://c/","C"]"#, origin: .agent)
        #expect(page.moving(to: "https://b/", title: "B") == page)
        let moved = page.moving(to: "https://d/", title: "B")
        #expect(moved.url == "https://d/" && moved.forward == "[]" && moved.origin == .agent)
        #expect((try? JSONDecoder().decode([String].self, from: Data(moved.back.utf8))) == ["https://a/", "A", "https://b/", "B"])
        #expect(BrowserPageHistory(url: "https://b/", back: "junk").moving(to: "https://d/", title: nil).back == #"["https://b/",""]"#)
        #expect(!BrowserPageHistory(url: "x").hasBack && page.hasBack && page.hasForward)
    }

    @Test(arguments: ["", "about:blank", "data:text/html,x", "https://x/" + String(repeating: "u", count: BrowserPageHistory.maxURL)])
    func aPageThatCantLoadAgainIsLeftOutAndTheTargetStillLoads(url: String) {
        let moved = BrowserPageHistory(url: url, back: #"["https://a/","A"]"#).moving(to: "https://d/", title: nil)
        #expect(moved.url == "https://d/" && moved.back == #"["https://a/","A"]"#)
    }

    /// The host refuses a list past its limits whole, so the oldest entries go.
    @Test func aFullHistoryDropsItsOldest() throws {
        func page(_ urls: [String]) throws -> BrowserPageHistory {
            BrowserPageHistory(url: "https://now/", back: String(decoding: try JSONEncoder().encode(urls.flatMap { [$0, "t"] }), as: UTF8.self))
        }
        func back(_ page: BrowserPageHistory) throws -> [String] { try JSONDecoder().decode([String].self, from: Data(page.back.utf8)) }
        let many = try page((0..<50).map { "https://x/\($0)" }).moving(to: "https://d/", title: "now")
        #expect(try back(many).count == 100 && back(many).first == "https://x/1" && back(many).suffix(2) == ["https://now/", "now"])
        let long = try page((0..<4).map { "https://x/" + String(repeating: "/", count: 7600) + "\($0)" }).moving(to: "https://d/", title: "now")
        #expect(long.back.utf8.count <= BrowserPageHistory.maxJSON)
        #expect(try back(long).count == 8 && back(long).first?.hasSuffix("1") == true)
    }

    @Test func memoryIsTheHostsRenderersTogether() async {
        let memory = LiveBrowserMemory(hostPID: { 10 }, processes: Processes())
        #expect(await memory.pageBytes() == 500)
        #expect(await LiveBrowserMemory(hostPID: { nil }, processes: Processes()).pageBytes() == 0)
    }

    /// Host 10: renderers 11 and 14 (below a helper), a GPU process 12. 20 is another app's renderer.
    private struct Processes: SimulatorProcessSource {
        func tree() -> ProcessTree { ProcessTree(parent: [10: 1, 11: 10, 12: 10, 13: 10, 14: 13, 20: 1]) }
        func name(of pid: Int32) -> String? { nil }
        func arguments(of pid: Int32) -> [String] { [11, 14, 20].contains(pid) ? ["Helper", "--type=renderer"] : ["Helper", "--type=gpu-process"] }
        func usage(of pid: Int32) -> ProcessUsage? {
            ProcessUsage(footprintBytes: [11: 200, 12: 1000, 14: 300, 20: 5000][pid] ?? 1, cpuNanoseconds: 0)
        }
    }
}
