#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The modifier's `openURL` as a link run below it sees it (a probe calls the environment action, as SwiftUI `Text`
/// does for a clicked `.link` run): web links never reach the inherited action (plain and ⌘-click both go to
/// `previewer.open` with the ⌘ state); `mailto:` and, without a previewer, web links go to the inherited action; every
/// other scheme reaches it only once the ask is accepted (#521).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LinkPreviewsModifierTests {
    /// #974: a surface keeps its previewer for life, so the "via" name is read when a card shows.
    @Test @MainActor func thePreviewersHostNameFollowsARename() {
        let host = Host()
        let previewer = LinkPreviewer(hostName: host.name, lookup: { _ in .unavailable }, cached: { _ in nil }, open: { _, _ in })
        host.name = "Renamed"
        #expect(previewer.hostName == "Renamed")
    }

    @MainActor private final class Host {
        var name = "Studio"
    }

    static let a = URL(string: "https://example.com/a")!
    static let b = URL(string: "https://example.com/b")!

    static func answer(_ title: String, _ url: URL) -> LinkPreviewCache.Outcome {
        .preview(LinkPreview(url: url.absoluteString, kind: .generic, title: title, fetchedAt: Date(timeIntervalSince1970: 0)))
    }

    @MainActor final class Log {
        var inherited: [URL] = []
        var opened: [(URL, Bool)] = []
        var lookups: [URL] = []
        var files: [String] = []
        var asked: [URL] = []
        var local: [URL] = []
        /// Links the probe has clicked (its `openURL` returned).
        var clicks = 0
        var entries: Int { inherited.count + opened.count + lookups.count + files.count + asked.count + local.count }
    }

    private struct Probe: View {
        let urls: [URL]
        let log: Log
        @Environment(\.openURL) private var openURL
        var body: some View {
            Color.clear.frame(width: 100, height: 100).task {
                // As a click would: after the view has appeared, one link at a time.
                for url in urls {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
                    openURL(url)
                    log.clicks += 1
                }
            }
        }
    }

    private struct Root: View {
        let urls: [URL]
        let item: String
        let previewer: LinkPreviewer?
        let state: LinkPreviewPresentation
        let commandDown: Bool
        let log: Log
        var files: TranscriptFiles?
        var accepts = false

        var body: some View {
            Probe(urls: urls, log: log)
                .modifier(LinkPreviewsModifier(
                    previewer: previewer, files: files, item: item, state: state, commandDown: { commandDown },
                    confirm: { [log, accepts] url in log.asked.append(url); return accepts }
                ))
                .environment(\.openURL, OpenURLAction { url in log.inherited.append(url); return .handled })
        }
    }

    @MainActor private final class Hosted {
        let host: NSHostingView<Root>
        let window: NSWindow

        init(_ root: Root) {
            host = NSHostingView(rootView: root)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
        }

        /// Lays out until `condition` holds (no deadline: the suite's limit bounds it).
        func until(_ condition: @MainActor () -> Bool) async -> Bool {
            await waitFor { host.layoutSubtreeIfNeeded(); return condition() }
        }

        /// Lays out until `log` has seen every click and then stayed unchanged for a quiet window: an ask's answer routes
        /// after the click returns, and a link that must open nothing has no event to wait for.
        func settle(clicks: Int, _ log: Log) async {
            _ = await until { log.clicks >= clicks }
            var seen = log.entries
            while await !staysFalse(for: .milliseconds(200), { host.layoutSubtreeIfNeeded(); return log.entries != seen }) {
                seen = log.entries
            }
        }

        isolated deinit { window.close() }
    }

    private func run(
        _ urls: [URL], commandDown: Bool = false, previewer hasPreviewer: Bool = true, opensFiles: Bool = false,
        opensLocal: Bool = false, accepts: Bool = false,
        lookup: @escaping @MainActor (URL) async -> LinkPreviewCache.Outcome = { _ in .unavailable }
    ) async throws -> (Log, LinkPreviewPresentation, Hosted) {
        let log = Log()
        let openLocal: (@MainActor (URL) -> Void)? = opensLocal ? { @MainActor url in log.local.append(url) } : nil
        let files = TranscriptFiles(
            session: SessionID(host: HostID(rawValue: "h"), local: "s"), thumbnails: TranscriptThumbnails(),
            open: { log.files.append($0) }, read: { _ in Data() }, openLocal: openLocal)
        let previewer = LinkPreviewer(
            hostName: nil, lookup: { log.lookups.append($0); return await lookup($0) }, cached: { _ in nil },
            open: { log.opened.append(($0, $1)) }
        )
        let state = LinkPreviewPresentation()
        let hosted = Hosted(Root(
            urls: urls, item: "row-1", previewer: hasPreviewer ? previewer : nil, state: state, commandDown: commandDown, log: log,
            files: opensFiles ? files : nil, accepts: accepts
        ))
        await hosted.settle(clicks: urls.count, log)
        return (log, state, hosted)
    }

    @Test func plainClickOpensThroughThePreviewerWithoutACard() async throws {
        let (log, state, _) = try await run([Self.a])
        #expect(log.opened.map(\.0) == [Self.a])
        #expect(log.opened.map(\.1) == [false])
        #expect(log.inherited.isEmpty)
        #expect(log.lookups.isEmpty)
        #expect(state.presented == nil)
    }

    @Test func commandClickOpensThroughThePreviewerWithCommand() async throws {
        let (log, state, _) = try await run([Self.a], commandDown: true)
        #expect(log.opened.map(\.0) == [Self.a])
        #expect(log.opened.map(\.1) == [true])
        #expect(log.inherited.isEmpty)
        #expect(log.lookups.isEmpty)
        #expect(state.presented == nil)
    }

    @Test func eachClickOpensAgain() async throws {
        let (log, _, _) = try await run([Self.a, Self.b])
        #expect(log.opened.map(\.0) == [Self.a, Self.b])
    }

    /// Hosts the modifier with no clicks and presents `url` through the shared state, as hover (#244) will.
    private func presentedHost(
        _ url: URL, lookup: @escaping @MainActor (URL) async -> LinkPreviewCache.Outcome
    ) async throws -> (Log, LinkPreviewPresentation, Hosted) {
        let (log, state, hosted) = try await run([], lookup: lookup)
        state.present(url, cached: nil)
        #expect(await hosted.until { log.lookups == [url] })
        return (log, state, hosted)
    }

    @MainActor final class Gate {
        var released = false
        var answered = false
    }

    @Test func aLateAnswerForTheReplacedLinkIsDropped() async throws {
        // A's answer is held until B's is shown, then let through: it must not replace B's.
        let gate = Gate()
        let (log, state, hosted) = try await presentedHost(Self.a) { url in
            if url == Self.a {
                _ = await waitFor { gate.released }
                gate.answered = true
            }
            return Self.answer(url == Self.a ? "A" : "B", url)
        }
        state.present(Self.b, cached: nil)
        #expect(await hosted.until { state.outcome == Self.answer("B", Self.b) })
        gate.released = true
        #expect(await hosted.until { gate.answered })
        #expect(await staysFalse(for: .milliseconds(200)) {
            hosted.host.layoutSubtreeIfNeeded()
            return state.presented != Self.b || state.outcome != Self.answer("B", Self.b)
        })
        #expect(log.lookups == [Self.a, Self.b])
        #expect(state.presented == Self.b)
        #expect(state.outcome == Self.answer("B", Self.b))
    }

    @Test func anotherItemInTheCellDropsTheCard() async throws {
        let (log, state, hosted) = try await presentedHost(Self.a) { Self.answer("A", $0) }
        try #require(state.presented == Self.a)
        try #require(await hosted.until { state.outcome == Self.answer("A", Self.a) })
        let root = hosted.host.rootView
        hosted.host.rootView = Root(
            urls: [], item: "row-2", previewer: root.previewer, state: root.state, commandDown: false, log: log
        )
        #expect(await hosted.until { state.presented == nil })
        #expect(state.presented == nil)
        #expect(state.outcome == nil)
    }

    static let ssh = URL(string: "ssh://root@example.com")!
    static let mail = URL(string: "mailto:a@example.com")!

    @Test func mailReachesTheInheritedActionWithoutAsking() async throws {
        let (log, _, _) = try await run([Self.mail])
        #expect(log.inherited == [Self.mail])
        #expect(log.asked.isEmpty)
    }

    /// #521: a non-web scheme asks; declined, nothing opens.
    @Test func aDeclinedAskOpensNothing() async throws {
        let dev = URL(string: "percolator-dev://session?id=h:1")!
        let (log, _, _) = try await run([Self.ssh, dev])
        #expect(log.asked == [Self.ssh, dev])
        #expect(log.inherited.isEmpty)
        #expect(log.opened.isEmpty)
    }

    @Test func anAcceptedAskOpensThroughTheInheritedAction() async throws {
        let (log, _, hosted) = try await run([Self.ssh], accepts: true)
        #expect(await hosted.until { log.inherited == [Self.ssh] })
        #expect(log.asked == [Self.ssh])
    }

    /// #521: without a previewer or files the modifier still routes: nothing reaches the system unasked.
    @Test func withNeitherPreviewerNorFilesOtherSchemesStillAsk() async throws {
        let (log, _, _) = try await run([Self.ssh, URL(string: "docs/spec.md")!], previewer: false)
        #expect(log.asked == [Self.ssh])
        #expect(log.inherited.isEmpty)
    }

    /// #521: a `file:` URL outside the transcript rules goes to the host's default-app gate (which asks itself), or does
    /// nothing where there is none (a remote host, iOS).
    @Test func refusedFileURLsGoToTheHostsGateOrNowhere() async throws {
        let command = URL(string: "file:///tmp/../Users/me/run.command")!
        let (log, _, _) = try await run([command], opensFiles: true, opensLocal: true)
        #expect(log.local == [command])
        #expect(log.inherited.isEmpty && log.asked.isEmpty && log.files.isEmpty)
        let (remote, _, _) = try await run([command], opensFiles: true)
        #expect(remote.local.isEmpty && remote.inherited.isEmpty && remote.asked.isEmpty)
    }

    @Test func withoutAPreviewerTheInheritedActionStays() async throws {
        let (log, _, _) = try await run([Self.a], previewer: false)
        #expect(log.inherited == [Self.a])
    }

    /// #477: file links open the file's preview tab through the host's `TranscriptFiles`, previewer or not.
    @Test func fileLinksOpenThroughTheFiles() async throws {
        let links = [URL(string: "percolator-file:docs/a%20b.md")!, URL(string: "/tmp/cv.pdf")!, Self.a]
        let (log, _, _) = try await run(links, opensFiles: true)
        #expect(log.files == ["docs/a b.md", "/tmp/cv.pdf"])
        #expect(log.opened.map(\.0) == [Self.a])
        #expect(log.inherited.isEmpty)
        let (alone, _, _) = try await run([URL(string: "docs/spec.md")!, Self.a], previewer: false, opensFiles: true)
        #expect(alone.files == ["docs/spec.md"])
        #expect(alone.inherited == [Self.a])
    }

    @Test func withoutFilesAFileLinkDoesNothing() async throws {
        let (log, _, _) = try await run([URL(string: "docs/spec.md")!])
        #expect(log.inherited.isEmpty)
        #expect(log.files.isEmpty)
        #expect(log.asked.isEmpty)
    }

    @MainActor final class Seen {
        var bubble: LinkHoverDestination?
        var appeared = false
    }

    private struct BubbleProbe: View {
        let seen: Seen
        @Environment(\.linkHoverDestination) private var bubble
        var body: some View {
            Color.clear.frame(width: 10, height: 10).onAppear {
                seen.bubble = bubble
                seen.appeared = true
            }
        }
    }

    /// Prose `Text`s in the cell report their hovered link to the cell's previewer's bubble (#535); no previewer, none.
    @Test(arguments: [true, false])
    func linksBelowReportToThePreviewersBubble(hasPreviewer: Bool) async throws {
        let previewer = LinkPreviewer(hostName: nil, lookup: { _ in .unavailable }, cached: { _ in nil }, open: { _, _ in })
        let seen = Seen()
        let host = NSHostingView(rootView: BubbleProbe(seen: seen).linkPreviews(hasPreviewer ? previewer : nil, files: nil, item: "r"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        #expect(await HostFixtures.eventually { seen.appeared })
        #expect(seen.bubble === (hasPreviewer ? previewer.hover : nil))
    }
}
#endif
