import SwiftUI
import Testing
@testable import PercolatorUI

/// Finished Markdown parsed off the main thread on request, deduped per text, landing on main (#629).
@MainActor @Suite(.timeLimit(.minutes(1))) struct MarkdownParsesTests {
    static func parses() -> MarkdownParses { MarkdownParses(cache: MarkdownBlockCache(countLimit: 50)) }

    @Test func aRequestParsesOffMainAndCallsBackOnMainOnce() async {
        let parses = Self.parses()
        var calls = 0
        parses.request("Some **bold**", linkingFiles: false) {
            MainActor.assertIsolated()
            calls += 1
        }
        #expect(await HostFixtures.eventually { calls == 1 })
        #expect(parses.cache.cached("Some **bold**", linkingFiles: false) != nil)
        #expect(parses.cache.parses == 1)
        #expect(parses.cache.mainThreadParses == 0)
        #expect(parses.landed == 1)
        #expect(parses.inFlight == 0)
    }

    @Test func requestsForOneTextWhileItParsesShareOneParse() async {
        let parses = Self.parses()
        parses.holdsParses = true
        var calls = [String]()
        parses.request("same", linkingFiles: false) { calls.append("a") }
        parses.request("same", linkingFiles: false) { calls.append("b") }
        parses.request("same", linkingFiles: false)
        parses.request("same", linkingFiles: true) { calls.append("linked") }
        #expect(parses.inFlight == 2)
        parses.holdsParses = false
        #expect(await HostFixtures.eventually { calls.count == 3 })
        #expect(Set(calls) == ["a", "b", "linked"])
        #expect(parses.cache.parses == 2)
        #expect(parses.inFlight == 0)
    }

    @Test func aTextPrewarmedWhileItsRequestWaitedIsNotParsedAgain() async {
        let parses = Self.parses()
        parses.holdsParses = true
        var landed = false
        parses.request("both", linkingFiles: false) { landed = true }
        _ = parses.cache.parse("both", linkingFiles: false)  // A prewarm batch got there first.
        parses.holdsParses = false
        #expect(await HostFixtures.eventually { landed })
        #expect(parses.cache.parses == 1)
    }

    @Test func aCachedTextCallsBackAtOnceWithoutParsing() {
        let parses = Self.parses()
        _ = parses.cache.parse("ready", linkingFiles: false)
        var called = false
        parses.request("ready", linkingFiles: false) { called = true }
        #expect(called)
        #expect(parses.cache.parses == 1)
        #expect(parses.inFlight == 0)
    }

    @Test func aPrewarmBatchLandsOnceWhenItFinishes() async {
        let parses = Self.parses()
        MarkdownPrewarm.schedule(["one", "two", "three"], linkingFiles: false, parses: parses)
        #expect(await HostFixtures.eventually { parses.landed == 1 })
        #expect(parses.cache.parses == 3)
        #expect(parses.cache.mainThreadParses == 0)
    }

    // MARK: What a finished text shows before its parse lands

    @Test func aParsedTextShowsItsBlocksLinkedAsAsked() {
        let blocks = AgentMarkdown.parse("x", imageScheme: nil)
        #expect(PendingMarkdownShown.choose(cached: blocks, streamed: nil) == .blocks(blocks, finished: true))
        #expect(PendingMarkdownShown.choose(cached: blocks, streamed: [.rule]) == .blocks(blocks, finished: true))
    }

    @Test func anUnparsedTextKeepsItsStreamedBlocksElseASkeleton() {
        #expect(PendingMarkdownShown.choose(cached: nil, streamed: [.rule]) == .blocks([.rule], finished: false))
        #expect(PendingMarkdownShown.choose(cached: nil, streamed: []) == .skeleton)
        #expect(PendingMarkdownShown.choose(cached: nil, streamed: nil) == .skeleton)
    }

    /// A line per source line (at least one, at most `maxLines`), at the width it gets.
    @Test func theSkeletonHasALinePerSourceLine() {
        let text = "# Title\n\nA paragraph.\n\n- one\n- two"
        for width in [300.0, 600.0] {
            let size = MarkdownSkeletonLayout(text: text).sizeThatFits(width: width)
            #expect(Double(size.width) == width)
            #expect(Double(size.height) == 6 * MarkdownSkeleton.lineHeight)
        }
        let long = String(repeating: "line\n", count: 100)
        #expect(Double(MarkdownSkeletonLayout(text: long).sizeThatFits(width: 300).height)
            == Double(MarkdownSkeleton.maxLines) * MarkdownSkeleton.lineHeight)
    }

    @Observable @MainActor final class Shown {
        var text: String
        init(_ text: String) { self.text = text }
    }

    struct Changing: View {
        let shown: Shown
        var body: some View { MarkdownBlock(text: shown.text, isStreaming: false) }
    }

    static func window(_ host: NSViewController) -> NSWindow {
        let window = TestWindow(width: 500, height: 400)
        window.contentViewController = host
        window.show()
        return window
    }

    @Test func aPendingViewWhoseTextChangesAsksForTheNewText() async {
        let parses = Self.parses()
        parses.holdsParses = true
        let shown = Shown("first *version*")
        let host = NSHostingController(rootView: Changing(shown: shown).environment(\.markdownParses, parses))
        let window = Self.window(host)
        defer { window.close() }
        #expect(await HostFixtures.eventually { parses.inFlight == 1 })
        shown.text = "second *version*"
        #expect(await HostFixtures.eventually { parses.inFlight == 2 })
        parses.holdsParses = false
        #expect(await HostFixtures.eventually { parses.cache.cached("second *version*", linkingFiles: false) != nil })
        #expect(parses.cache.mainThreadParses == 0)
    }

    /// The cache drops texts by count while their views are on screen (#1661): they stay drawn, whatever lands next.
    @Test func aTextTheCacheDroppedWhileShownStaysDrawn() async throws {
        let parses = MarkdownParses(cache: MarkdownBlockCache(countLimit: 1))
        parses.holdsParses = true
        let text = (1...30).map { "- item \($0)" }.joined(separator: "\n")  // Taller than its skeleton.
        let host = NSHostingController(rootView: MarkdownBlock(text: text, isStreaming: false).environment(\.markdownParses, parses))
        let window = Self.window(host)
        defer { window.close() }
        func height() -> Double { Double(host.sizeThatFits(in: CGSize(width: 500, height: 0)).height) }
        #expect(await HostFixtures.eventually { parses.inFlight == 1 })
        parses.holdsParses = false
        let rendered = NSHostingController(rootView: AgentMarkdownBlocks(blocks: AgentMarkdown.parse(text, imageScheme: nil), fileRow: nil))
        let expected = Double(rendered.sizeThatFits(in: CGSize(width: 500, height: 0)).height)
        let skeleton = Double(MarkdownSkeletonLayout(text: text).sizeThatFits(width: 500).height)
        try #require(abs(expected - skeleton) > 1)
        #expect(await HostFixtures.eventually { abs(height() - expected) < 0.5 })

        let landed = parses.landed
        for other in ["one", "two"] { parses.request(other, linkingFiles: false) }
        #expect(await HostFixtures.eventually { parses.landed == landed + 2 })
        try #require(parses.cache.cached(text, linkingFiles: false) == nil)
        host.view.layoutSubtreeIfNeeded()
        #expect(abs(height() - expected) < 0.5)
    }

    @Test func aHostThatParsesOnAMissDrawsTheTextAtOnce() {
        let parses = Self.parses()
        let text = "Intro.\n\n```swift\nlet a = 1\n```"
        let host = NSHostingController(rootView: MarkdownBlock(text: text, isStreaming: false)
            .environment(\.markdownParses, parses).environment(\.markdownParsesOnMiss, true))
        _ = host.sizeThatFits(in: CGSize(width: 500, height: 0))
        #expect(parses.cache.parses == 1)
        #expect(parses.cache.cached(text, linkingFiles: false) != nil)
        #expect(parses.inFlight == 0)
    }

    @Test func aPendingViewDrawsTheSkeletonThenTheParsedText() async throws {
        let parses = Self.parses()
        parses.holdsParses = true
        let text = "Intro paragraph.\n\n```swift\nlet a = 1\nlet b = 2\n```\n\nOutro."
        let view = MarkdownBlock(text: text, isStreaming: false).environment(\.markdownParses, parses)
        let host = NSHostingController(rootView: view)
        // In a window: the view asks for its parse when it appears.
        let window = TestWindow(width: 500, height: 400)
        window.contentViewController = host
        window.show()
        defer { window.close() }
        func height() -> Double { Double(host.sizeThatFits(in: CGSize(width: 500, height: 0)).height) }
        #expect(await HostFixtures.eventually { parses.inFlight == 1 })
        #expect(abs(height() - Double(MarkdownSkeletonLayout(text: text).sizeThatFits(width: 500).height)) < 0.5)
        #expect(parses.cache.mainThreadParses == 0)
        parses.holdsParses = false
        #expect(await HostFixtures.eventually { parses.inFlight == 0 })
        let rendered = NSHostingController(rootView: AgentMarkdownBlocks(
            blocks: try #require(parses.cache.cached(text, linkingFiles: false)), fileRow: nil))
        let expected = Double(rendered.sizeThatFits(in: CGSize(width: 500, height: 0)).height)
        #expect(await HostFixtures.eventually { abs(height() - expected) < 0.5 })
        #expect(parses.cache.mainThreadParses == 0)
    }
}
