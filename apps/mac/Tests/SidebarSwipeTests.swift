import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

/// #1581: a swipe in the real sidebar moves lists that are there already, and shows its space only once it has landed:
/// either work, as the fingers start or lift, would hold the frames that follow.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SidebarSwipeTests {
    typealias F = HostScopeFixtures
    nonisolated static let host = HostID(rawValue: "h")
    nonisolated static let spaces = ["one", "two", "three"].map { SpaceID(host: host, local: $0) }

    /// Three spaces of four projects with six sessions each.
    final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let sink: AsyncStream<SequencedEvent>.Continuation

        init() {
            var projects: [Project] = [], sessions: [Session] = [], placed: [ProjectID: SpaceID] = [:]
            for space in spaces {
                for index in 0..<4 {
                    let project = ProjectID(host: host, local: "\(space.local)-\(index)")
                    projects.append(Project(id: project, name: project.local, path: "/\(project.local)", isGitRepository: true))
                    placed[project] = space
                    for number in 0..<6 {
                        let name = "\(project.local)-\(number)"
                        sessions.append(Session(
                            id: SessionID(host: host, local: name), projectID: project, name: name, workspace: .root, status: .idle, agents: [],
                            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)))
                    }
                }
            }
            let layout = SidebarLayout(
                entries: projects.map { .project($0.id) }, spaces: spaces.map { SidebarSpace(id: $0, name: $0.local) }, projectSpaces: placed)
            welcome = Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host,
                              snapshot: Snapshot(projects: projects, sessions: sessions, sidebar: layout), seq: 0)
            (events, sink) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async { sink.finish() }
    }

    struct Connector: DaemonConnecting {
        func connect() async throws -> any DaemonLink { Link() }
    }

    private func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
        (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    /// Each list's rows, by its table.
    private func rows(in view: NSView) -> [ObjectIdentifier: Set<ObjectIdentifier>] {
        Dictionary(uniqueKeysWithValues: views(NSTableView.self, in: view).map { table in
            (ObjectIdentifier(table), Set(views(NSTableRowView.self, in: table).map { ObjectIdentifier($0) }))
        })
    }

    /// The tables that show, by where they are from the window's left.
    private func onTrack(in view: NSView) -> [CGFloat] {
        views(NSTableView.self, in: view).map { $0.convert($0.bounds, to: nil).minX }.filter { $0 > SpacePagePlace.parked / 2 }.sorted()
    }

    private struct Hosted {
        let app: AppModel
        let scene: SceneModel
        let window: NSWindow
        let content: NSView
        let anchor: SpaceGesturesAnchor.AnchorView

        @MainActor var shown: SpaceID? { scene.shownSpace(in: app.store.sidebar) }

        @MainActor func close() async {
            window.close()
            await app.hosts.stopAll()
        }
    }

    /// The sidebar, 280 points wide, at rest with every list built.
    private func hosted() async throws -> Hosted {
        let app = AppModel(options: F.options(), hosts: F.hosts(local: Connector()))
        app.hosts.startAll()
        #expect(await F.eventually { app.store.sidebar.spaces.count == 3 })
        let scene = SceneModel()
        let window = TestWindow(size: NSSize(width: 900, height: 800))
        window.contentView = NSHostingView(rootView: HStack(spacing: 0) {
            SidebarView(scene: scene, host: app.local).frame(width: 280)
            Color.clear
        }.environment(app))
        window.show()
        let content = try #require(window.contentView)
        // All built, with rows, and out of the window: over the workspace they would take its drops.
        #expect(await F.eventually {
            let rows = rows(in: content)
            return rows.count == 3 && rows.values.allSatisfy { $0.count > 10 } && onTrack(in: content) == [0]
        })
        let anchor = try #require(views(SpaceGesturesAnchor.AnchorView.self, in: content).first)
        return Hosted(app: app, scene: scene, window: window, content: content, anchor: anchor)
    }

    @Test func aSwipeMakesNoListAndNoRow() async throws {
        let hosted = try await hosted()
        let (scene, content, anchor) = (hosted.scene, hosted.content, hosted.anchor)
        #expect(views(NSTableView.self, in: content).allSatisfy { !$0.acceptsFirstResponder }, "no key reaches a list out of sight")
        let atRest = rows(in: content)

        anchor.pan(.start(dx: -10))
        #expect(await F.eventually { onTrack(in: content) == [-10, 270] })
        #expect(rows(in: content) == atRest)
        anchor.pan(.cancel)
        #expect(await F.eventually { onTrack(in: content) == [0] })

        anchor.pan(.start(dx: -10))
        anchor.pan(.end(dx: -40, velocity: -900))
        #expect(hosted.shown == Self.spaces[0] && scene.landingSpace == Self.spaces[1], "the slide comes first")
        #expect(await F.eventually { hosted.shown == Self.spaces[1] && scene.landingSpace == nil && onTrack(in: content) == [0] })
        await hosted.close()
    }

    /// Dragged the whole way there is nothing left to slide: the space shows all the same.
    @Test func aSwipeOfTheFullWidthShowsItsSpace() async throws {
        let hosted = try await hosted()
        hosted.anchor.pan(.start(dx: -10))
        hosted.anchor.pan(.move(dx: -400))
        #expect(await F.eventually { onTrack(in: hosted.content) == [-280, 0] })
        hosted.anchor.pan(.end(dx: -400, velocity: 0))
        #expect(await F.eventually { hosted.shown == Self.spaces[1] && onTrack(in: hosted.content) == [0] })
        await hosted.close()
    }

    /// ⌃3 with the fingers still down: they move nothing more, and the slide arrives.
    @Test func aSwitchDuringASwipeSlidesOnUnderTheFingers() async throws {
        let hosted = try await hosted()
        hosted.anchor.pan(.start(dx: -10))
        #expect(await F.eventually { onTrack(in: hosted.content).count == 2 })
        hosted.scene.showSpace(Self.spaces[2], in: hosted.app.store)
        #expect(await F.eventually { onTrack(in: hosted.content) != [-10, 270] })
        hosted.anchor.pan(.move(dx: -20))
        #expect(await F.eventually { hosted.shown == Self.spaces[2] && onTrack(in: hosted.content) == [0] })
        await hosted.close()
    }
}
