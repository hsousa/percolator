import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import Percolator_Dev

/// The daemon toolbar's features (#320): clear-site, appearance, the empty state and the dev-server lease.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserDaemonToolbarTests {
    static let tabID = BrowserSceneTests.tab

    static func tab(_ url: String, appearance: BrowserAppearance? = nil) -> BrowserTab {
        BrowserTab(id: tabID, url: url, appearance: appearance)
    }

    // MARK: Clear site

    @Test func theClearTargetIsTheCanonicalSiteOfAWebURL() {
        #expect(BrowserSiteClear.site(of: Self.tab("https://docs.example.co.uk/a?b=1")) == "example.co.uk")
        #expect(BrowserSiteClear.site(of: Self.tab("http://www.example.com:8080/")) == "example.com")
        #expect(BrowserSiteClear.site(of: Self.tab("http://localhost:3000/")) == "localhost")
        #expect(BrowserSiteClear.site(of: Self.tab("http://127.0.0.1:3000/")) == "127.0.0.1")
    }

    @Test func thereIsNoClearTargetWithoutAWebSiteOrForAnIPv6Literal() {
        #expect(BrowserSiteClear.site(of: nil) == nil)
        #expect(BrowserSiteClear.site(of: Self.tab("")) == nil)
        #expect(BrowserSiteClear.site(of: Self.tab("about:blank")) == nil)
        #expect(BrowserSiteClear.site(of: Self.tab("file:///tmp/a.html")) == nil)
        #expect(BrowserSiteClear.site(of: Self.tab("chrome://settings")) == nil)
        #expect(BrowserSiteClear.site(of: Self.tab("http://[::1]:3000/")) == nil, "the host rejects IPv6 literals")
    }

    @Test func clearingIsEnabledOnlyWithASiteAWritableHostAndNoClearRunning() {
        #expect(BrowserSiteClear.isEnabled(site: "a.test", hostReadOnly: false, isClearing: false, hasProject: true))
        #expect(!BrowserSiteClear.isEnabled(site: nil, hostReadOnly: false, isClearing: false, hasProject: true))
        #expect(!BrowserSiteClear.isEnabled(site: "a.test", hostReadOnly: true, isClearing: false, hasProject: true))
        #expect(!BrowserSiteClear.isEnabled(site: "a.test", hostReadOnly: false, isClearing: true, hasProject: true))
        #expect(!BrowserSiteClear.isEnabled(site: "a.test", hostReadOnly: false, isClearing: false, hasProject: false))
    }

    @Test func theConfirmationNamesTheSiteAndSaysCookiesAndStorageForEveryProject() {
        #expect(BrowserSiteClear.menuTitle(site: "a.test") == "Clear Cookies and Storage for a.test…")
        #expect(BrowserSiteClear.dialogTitle(site: "a.test") == "Clear cookies and storage for a.test?")
        let message = BrowserSiteClear.dialogMessage(site: "a.test")
        #expect(message.contains("a.test"))
        #expect(message.contains("cookies and storage"))
        #expect(message.contains("every project"))
        #expect(!message.lowercased().contains("site data"))
        #expect(!BrowserSiteClear.menuTitle(site: nil).isEmpty)
    }

    @Test func aClearRunsOnceAtATimeAndReportsItsOutcome() async {
        let model = BrowserSiteClearModel()
        let gate = AsyncStream<Void>.makeStream()
        var calls = 0
        let first = Task { @MainActor in
            await model.clear(site: "a.test") {
                calls += 1
                for await _ in gate.stream { break }
            }
        }
        while !model.isClearing { await Task.yield() }
        await model.clear(site: "a.test") { calls += 1 }
        #expect(calls == 1, "a second clear while one runs is ignored")
        gate.continuation.yield()
        await first.value
        #expect(!model.isClearing)
        #expect(model.notice == .cleared(site: "a.test"))
        model.dismissNotice()
        #expect(model.notice == nil)
    }

    @Test func aRefusedClearShowsItsMessage() async {
        let model = BrowserSiteClearModel()
        await model.clear(site: "a.test") { throw ProtocolError(code: .browserUnavailable, message: "no host") }
        #expect(!model.isClearing)
        guard case .failed(let message)? = model.notice else {
            Issue.record("expected a failure notice")
            return
        }
        #expect(!message.isEmpty)
    }

    // MARK: Appearance

    @Test func theAppearanceMenuMapsTheStoredOverride() {
        #expect(BrowserAppearanceChoice(nil) == .system)
        #expect(BrowserAppearanceChoice(.light) == .light)
        #expect(BrowserAppearanceChoice(.dark) == .dark)
        #expect(BrowserAppearanceChoice.system.stored == nil, "System clears the override")
        #expect(BrowserAppearanceChoice.light.stored == .light)
        #expect(BrowserAppearanceChoice.dark.stored == .dark)
        #expect(BrowserAppearanceChoice.allCases.map(\.accessibilityIdentifier) == [
            "browser-menu-appearance-system", "browser-menu-appearance-light", "browser-menu-appearance-dark",
        ])
        #expect(BrowserAppearanceChoice.allCases.map(\.label) == ["System", "Light", "Dark"])
        for choice in BrowserAppearanceChoice.allCases { #expect(BrowserAppearanceChoice(choice.stored) == choice) }
    }

    // MARK: Empty state

    @Test func theEmptyStateShowsOnlyForABlankTabThatExists() {
        #expect(BrowserDaemonTabURL.showsEmptyState(Self.tab("")))
        #expect(BrowserDaemonTabURL.showsEmptyState(Self.tab("about:blank")))
        #expect(!BrowserDaemonTabURL.showsEmptyState(Self.tab("https://a.test/")))
        #expect(!BrowserDaemonTabURL.showsEmptyState(Self.tab("about:blank#x")))
        #expect(!BrowserDaemonTabURL.showsEmptyState(nil), "a tab the session no longer has shows nothing")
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

    // MARK: Dev-server lease

    private final class Probe: FollowingSession {
        func start(after previous: Task<Void, Never>?) {}
        func stop() async {}
    }

    @Test func theLeaseIsTakenOnceAndGivenBackOnce() {
        var made = 0
        var released = 0
        var lease: SessionLease<Probe>?
        let acquire: () -> SessionLease<Probe> = {
            made += 1
            return SessionLease(session: Probe(), release: { released += 1 })
        }
        BrowserPortsFollow.update(&lease, follows: true, acquire: acquire)
        BrowserPortsFollow.update(&lease, follows: true, acquire: acquire)
        #expect(made == 1 && released == 0)
        BrowserPortsFollow.update(&lease, follows: false, acquire: acquire)
        BrowserPortsFollow.update(&lease, follows: false, acquire: acquire)
        BrowserPortsFollow.release(&lease)
        #expect(released == 1 && lease == nil)
    }

    /// The toolbar disappears (release) and reappears with the popover still shown: `onAppear` re-follows, so the lease
    /// is back (a popover left open never sits on a list that stays empty).
    @Test func aReappearWhileThePopoverIsShownTakesTheLeaseAgain() {
        var made = 0
        var released = 0
        var lease: SessionLease<Probe>?
        let acquire: () -> SessionLease<Probe> = {
            made += 1
            return SessionLease(session: Probe(), release: { released += 1 })
        }
        let showsServers = true
        BrowserPortsFollow.update(&lease, follows: showsServers, acquire: acquire)
        BrowserPortsFollow.release(&lease)
        #expect(made == 1 && released == 1 && lease == nil)
        BrowserPortsFollow.update(&lease, follows: showsServers, acquire: acquire)
        #expect(made == 2 && released == 1 && lease != nil)
        BrowserPortsFollow.update(&lease, follows: false, acquire: acquire)
        #expect(released == 2 && lease == nil, "a reappear with the popover closed holds nothing")
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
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
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let away = NSView(frame: frame)
        defer { window.contentView = away }

        window.contentView = hosting
        window.orderFront(nil)
        #expect(try await eventually { host.portsSessions.existing(session.id) != nil }, "the lease is taken on appear")

        window.contentView = away
        #expect(try await eventually { host.portsSessions.existing(session.id) == nil }, "the lease is given back on disappear")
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
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        #expect(try await eventually { host.portsSessions.existing(blank.id) != nil })
        window.contentView = NSView(frame: frame)
        #expect(try await eventually { host.portsSessions.existing(blank.id) == nil })
        window.close()
    }
}
