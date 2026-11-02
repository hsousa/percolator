#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The modifier's `openURL` as a link run below it sees it (a probe calls the environment action, as SwiftUI `Text`
/// does for a clicked `.link` run): web links never reach the inherited action (plain click previews, ⌘-click goes to
/// `previewer.open`); other schemes go to the inherited action; nil previewer leaves the inherited action in place.
@MainActor
@Suite struct LinkPreviewsModifierTests {
    static let a = URL(string: "https://example.com/a")!
    static let b = URL(string: "https://example.com/b")!

    static func answer(_ title: String, _ url: URL) -> LinkPreviewCache.Outcome {
        .preview(LinkPreview(url: url.absoluteString, kind: .generic, title: title, fetchedAt: Date(timeIntervalSince1970: 0)))
    }

    @MainActor final class Log {
        var inherited: [URL] = []
        var opened: [URL] = []
        var lookups: [URL] = []
    }

    private struct Probe: View {
        let urls: [URL]
        @Environment(\.openURL) private var openURL
        var body: some View {
            Color.clear.frame(width: 100, height: 100).task {
                // As a click would: after the view has appeared, one link at a time.
                for url in urls {
                    try? await Task.sleep(for: .milliseconds(100))
                    openURL(url)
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

        var body: some View {
            Probe(urls: urls)
                .modifier(LinkPreviewsModifier(previewer: previewer, item: item, state: state, commandDown: { commandDown }))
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

        func settle(_ milliseconds: Int) async throws {
            for _ in 0 ..< milliseconds / 20 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        isolated deinit { window.close() }
    }

    private func run(
        _ urls: [URL], commandDown: Bool = false, previewer hasPreviewer: Bool = true,
        lookup: @escaping @MainActor (URL) async -> LinkPreviewCache.Outcome = { _ in .unavailable }
    ) async throws -> (Log, LinkPreviewPresentation, Hosted) {
        let log = Log()
        let previewer = LinkPreviewer(
            hostName: nil, lookup: { log.lookups.append($0); return await lookup($0) }, cached: { _ in nil },
            open: { log.opened.append($0) }
        )
        let state = LinkPreviewPresentation()
        let hosted = Hosted(Root(
            urls: urls, item: "row-1", previewer: hasPreviewer ? previewer : nil, state: state, commandDown: commandDown, log: log
        ))
        try await hosted.settle(100 * urls.count + 400)
        return (log, state, hosted)
    }

    @Test func plainClickPreviewsAndLooksUp() async throws {
        let (log, state, _) = try await run([Self.a])
        #expect(log.inherited.isEmpty)
        #expect(log.opened.isEmpty)
        #expect(log.lookups == [Self.a])
        #expect(state.presented == Self.a)
        #expect(state.outcome == .unavailable)
    }

    @Test func aLateAnswerForTheReplacedLinkIsDropped() async throws {
        let (log, state, _) = try await run([Self.a, Self.b]) { url in
            if url == Self.a { try? await Task.sleep(for: .milliseconds(300)) }
            return Self.answer(url == Self.a ? "A" : "B", url)
        }
        #expect(log.lookups == [Self.a, Self.b])
        #expect(state.presented == Self.b)
        #expect(state.outcome == Self.answer("B", Self.b))
    }

    @Test func anotherItemInTheCellDropsTheCard() async throws {
        let (log, state, hosted) = try await run([Self.a])
        try #require(state.presented == Self.a)
        var root = hosted.host.rootView
        root = Root(urls: [], item: "row-2", previewer: root.previewer, state: root.state, commandDown: false, log: log)
        hosted.host.rootView = root
        try await hosted.settle(100)
        #expect(state.presented == nil)
        #expect(state.outcome == nil)
    }

    @Test func commandClickOpensThroughThePreviewer() async throws {
        let (log, state, _) = try await run([Self.a], commandDown: true)
        #expect(log.opened == [Self.a])
        #expect(log.inherited.isEmpty)
        #expect(log.lookups.isEmpty)
        #expect(state.presented == nil)
    }

    @Test func otherSchemesReachTheInheritedAction() async throws {
        let (log, _, _) = try await run([URL(string: "mailto:a@example.com")!, URL(string: "percolator-dev://session?id=h:1")!])
        #expect(log.inherited == [URL(string: "mailto:a@example.com")!, URL(string: "percolator-dev://session?id=h:1")!])
        #expect(log.opened.isEmpty)
    }

    @Test func withoutAPreviewerTheInheritedActionStays() async throws {
        let (log, _, _) = try await run([Self.a], previewer: false)
        #expect(log.inherited == [Self.a])
    }
}
#endif
