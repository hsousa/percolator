import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

/// The daemon toolbar's features (#320): clear-site, appearance, the empty state and the dev-server lease.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserDaemonToolbarTests {
    static let tabID = BrowserSceneTests.tab

    static func tab(_ url: String, appearance: BrowserAppearance? = nil) -> BrowserTab {
        BrowserTab(id: tabID, url: url, appearance: appearance)
    }

    /// Blank + healthy overlay -> empty state; blank + failing overlay -> the overlay wins; a loaded tab -> neither.
    @Test func theOverlaysFailureWinsOverTheEmptyState() {
        let refusal = ProtocolError(code: .internalError, message: "no host")
        let local: [(BrowserHostOverlayContent, Bool)] = [
            (.none, false), (.loading, false), (.blank, true), (.unavailable(refusal), true),
        ]
        for (content, failure) in local {
            #expect(content.isFailure == failure)
            #expect(BrowserDaemonTabURL.showsEmptyState(Self.tab(""), overlayShowsFailure: content.isFailure) == !failure)
            #expect(!BrowserDaemonTabURL.showsEmptyState(Self.tab("https://a.test/"), overlayShowsFailure: content.isFailure))
        }
        let remote: [(BrowserRemoteOverlayContent, Bool)] = [
            (.none, false), (.connecting, false), (.reconnecting, false),
            (.tabGone, true), (.ended("x"), true), (.failed("x"), true),
        ]
        for (content, failure) in remote {
            #expect(content.isFailure == failure)
            #expect(BrowserDaemonTabURL.showsEmptyState(Self.tab("about:blank"), overlayShowsFailure: content.isFailure) == !failure)
        }
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        await waitFor { condition() }
    }

    /// The empty state hosted in a window holds the session's `PortsSession` while it is on screen and releases it when
    /// the view goes (tab closed, switched away, window closed).
    @Test func theEmptyStateLeasesThePortsWhileShownAndReleasesThemWhenItGoes() async throws {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let host = model.local
        let session = BrowserSceneTests.session(layout: SessionLayout(side: [.browser(Self.tabID)], sideCollapsed: false))
        let frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let hosting = NSHostingView(rootView: BrowserEmptyStateLeased(session: session.id, host: host) { _ in })
        hosting.frame = frame
        let window = TestWindow(size: frame.size)
        defer { window.close() }
        let away = NSView(frame: frame)
        defer { window.contentView = away }

        window.contentView = hosting
        window.show()
        #expect(try await eventually { host.portsSessions.existing(session.id) != nil }, "the lease is taken on appear")

        window.contentView = away
        #expect(try await eventually { host.portsSessions.existing(session.id) == nil }, "the lease is given back on disappear")
    }

    /// The toolbar's Dev Servers button follows the ports while it is hidden too (it shows once a server runs), takes no
    /// room meanwhile, and gives them back when the toolbar goes.
    @Test func theHiddenServersButtonFollowsPortsAndTakesNoRoom() async throws {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let host = model.local
        let session = BrowserSceneTests.session(layout: SessionLayout(side: [.browser(Self.tabID)], sideCollapsed: false))
        let frame = NSRect(x: 0, y: 0, width: 200, height: 40)
        let hosting = NSHostingView(rootView: BrowserServersButton(session: session.id, host: host) { _ in })
        hosting.frame = frame
        let window = TestWindow(size: frame.size)
        defer { window.close() }
        window.contentView = hosting
        window.show()
        #expect(try await eventually { host.portsSessions.existing(session.id) != nil })
        #expect(hosting.fittingSize.width == 0)
        window.contentView = NSView(frame: frame)
        #expect(try await eventually { host.portsSessions.existing(session.id) == nil })
    }

    /// The daemon tab's empty state of a blank tab follows the ports; closing its window gives them back.
    @Test func aBlankDaemonTabFollowsPorts() async throws {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let host = model.local
        let blank = BrowserSceneTests.session(layout: SessionLayout(side: [.browser(Self.tabID)], sideCollapsed: false), url: "about:blank")
        let frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let hosting = NSHostingView(
            rootView: BrowserDaemonEmptyState(tabID: Self.tabID, session: blank, scene: SceneModel(), host: host))
        hosting.frame = frame
        let window = TestWindow(size: frame.size)
        window.contentView = hosting
        window.show()
        #expect(try await eventually { host.portsSessions.existing(blank.id) != nil })
        window.contentView = NSView(frame: frame)
        #expect(try await eventually { host.portsSessions.existing(blank.id) == nil })
        window.close()
    }

    @Test func theEmptyTabShowsTheServersSectionWhileLookingElseNewTab() {
        #expect(BrowserEmptyState.layout(servers: .loading) == .servers)
        #expect(BrowserEmptyState.layout(servers: .list) == .servers)
        #expect(BrowserEmptyState.layout(servers: .empty) == .newTab)
    }
}
