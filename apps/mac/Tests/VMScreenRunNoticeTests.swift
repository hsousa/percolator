import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// The app side of the screen-run notice (#1045): acknowledged once, remembered, and linked to its Settings row.
@MainActor @Suite(.timeLimit(.minutes(1))) struct VMScreenRunNoticeTests {
    typealias F = HostScopeFixtures

    private static func defaults() -> UserDefaults {
        let name = "vm-screen-run-notice-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// A daemon that knows of a screen run but has read no images, recording what it is asked.
    private final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        let asked = Mutex<[Request]>([])
        private let continuation: AsyncStream<SequencedEvent>.Continuation

        init() {
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "local"),
                snapshot: Snapshot(
                    projects: [], sessions: [], vmImage: VMImageState(screenRunAt: Date(timeIntervalSince1970: 1))), seq: 0)
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func request(_ request: Request) async throws -> Response {
            asked.withLock { $0.append(request) }
            return .accepted
        }

        func close() async { continuation.finish() }
    }

    private struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    /// The notice shows only once the images are read, so it must ask while it shows nothing.
    @Test func theHiddenNoticeAsksForTheImages() async {
        let link = Link()
        let app = AppModel(options: F.options(), hosts: F.hosts(local: Connector(link: link)), defaults: Self.defaults())
        app.local.store.start()
        let scene = SceneModel()
        let window = TestWindow(size: NSSize(width: 600, height: 100))
        window.contentView = NSHostingView(
            rootView: NoticedDetail(scene: scene, host: app.local) { Color.clear }.environment(app).environment(scene))
        window.show()
        #expect(await waitFor { link.asked.withLock { $0.contains(.vmImageStatus) } })
        window.orderOut(nil)
        window.contentView = nil
        await app.local.store.stop()
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func dismissingItIsRemembered() {
        let defaults = Self.defaults()
        let app = AppModel(options: F.options(), hosts: F.hosts(), defaults: defaults)
        #expect(!app.vmScreenRunNoticeSeen)
        app.dismissVMScreenRunNotice()
        #expect(app.vmScreenRunNoticeSeen)
        #expect(AppModel(options: F.options(), hosts: F.hosts(), defaults: defaults).vmScreenRunNoticeSeen)
    }

    @Test func openingItsSettingsShowsThisMacsBuildQueueAndAcknowledgesIt() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let app = AppModel(options: F.options(), hosts: hosts, defaults: Self.defaults())
        app.settingsHost = studio.ref
        var opened = false
        app.openVMImageSettings { opened = true }
        #expect(opened && app.vmScreenRunNoticeSeen)
        // nil = This Mac.
        #expect(app.settingsHost == nil)
        #expect(app.settingsTab == .buildQueue)
    }
}
