import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

/// #1623: rows slide behind the footer card's rounded top, and the list ends there: none draws or takes a click in the
/// gutters beside and below the card.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SidebarFooterLayoutTests {
    typealias F = HostScopeFixtures

    /// One project with more sessions than fit; a provider gives the footer its card.
    private final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let sink: AsyncStream<SequencedEvent>.Continuation

        init(providers: [ProviderInfo]) {
            let host = HostID(rawValue: "h")
            let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: "/p", isGitRepository: true)
            let sessions = (0..<40).map { index in
                Session(
                    id: SessionID(host: host, local: "s\(index)"), projectID: project.id, name: "s\(index)", workspace: .root, status: .idle,
                    agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
            }
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host,
                snapshot: Snapshot(projects: [project], sessions: sessions, providers: providers), seq: 0)
            (events, sink) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async { sink.finish() }
    }

    private struct Connector: DaemonConnecting {
        let providers: [ProviderInfo]
        func connect() async throws -> any DaemonLink { Link(providers: providers) }
    }

    private struct Hosted {
        let app: AppModel
        let window: NSWindow
        let content: NSView
        let table: NSTableView
        let list: NSScrollView

        @MainActor func close() async {
            window.close()
            await app.hosts.stopAll()
        }

        /// How far a view's lowest point is from the window's bottom.
        @MainActor func bottom(of view: NSView) -> CGFloat { view.convert(view.bounds, to: nil).minY }
        @MainActor func top(of view: NSView) -> CGFloat { view.convert(view.bounds, to: nil).maxY }
    }

    private static func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
        (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    private func hosted(providers: [ProviderInfo]) async throws -> Hosted {
        let app = AppModel(options: F.options(), hosts: F.hosts(local: Connector(providers: providers)))
        app.hosts.startAll()
        #expect(await F.eventually { app.store.sessions.count == 40 })
        let window = TestWindow(size: NSSize(width: 280, height: 500))
        window.contentView = NSHostingView(rootView: SidebarView(scene: SceneModel(), host: app.local).environment(app))
        window.show()
        let content = try #require(window.contentView)
        #expect(await F.eventually { (Self.views(NSTableView.self, in: content).first?.numberOfRows ?? 0) > 40 })
        let table = try #require(Self.views(NSTableView.self, in: content).first)
        return Hosted(app: app, window: window, content: content, table: table, list: try #require(table.enclosingScrollView))
    }

    /// The footer's own scroll view (the providers), once it has its height.
    private func providers(in hosted: Hosted) -> NSScrollView? {
        Self.views(NSScrollView.self, in: hosted.content).first {
            $0 !== hosted.list && $0.frame.height > 20 && hosted.bottom(of: $0) < 40
        }
    }

    @Test func theListEndsBehindTheFooterCardsTop() async throws {
        let hosted = try await hosted(providers: [SidebarFooterModelTests.claude, SidebarFooterModelTests.codex])
        #expect(await F.eventually { providers(in: hosted) != nil })
        let card = try #require(providers(in: hosted))
        // Past the rounded corners, no further.
        #expect(await F.eventually { abs(hosted.top(of: card) - RegionCard.cornerRadius - hosted.bottom(of: hosted.list)) < 0.5 })

        // The gap below the card belongs to no row.
        let gap = hosted.content.hitTest(NSPoint(x: 140, y: hosted.content.isFlipped ? hosted.content.bounds.height - 2 : 2))
        #expect(gap?.isDescendant(of: hosted.list) != true)

        // Scrolled to the end, the last row is whole above the card.
        let clip = hosted.list.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: 100_000), size: clip.bounds.size)).origin)
        hosted.list.reflectScrolledClipView(clip)
        let last = hosted.table.convert(hosted.table.rect(ofRow: hosted.table.numberOfRows - 1), to: nil)
        #expect(last.minY >= hosted.top(of: card) + RegionCard.gutter - 0.5)
        #expect(last.maxY <= hosted.top(of: hosted.list))
        await hosted.close()
    }

    /// Without a card the footer takes no room.
    @Test func withoutACardTheListReachesTheWindowsBottom() async throws {
        let hosted = try await hosted(providers: [])
        #expect(await F.eventually { abs(hosted.bottom(of: hosted.list)) < 0.5 })
        await hosted.close()
    }
}
