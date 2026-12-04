import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The daemon toolbar's rules both apps share (#320, #444): host chip, clear-site, appearance, the empty state, history
/// and the dev-server lease.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserToolbarRulesTests {
    static let tabID = BrowserTabID(host: HostID(rawValue: "h"), local: "t1")

    static func tab(_ url: String, appearance: BrowserAppearance? = nil, back: Bool = false, forward: Bool = false) -> BrowserTab {
        BrowserTab(id: tabID, url: url, canGoBack: back, canGoForward: forward, appearance: appearance)
    }

    // MARK: Host chip

    @Test func theChipNamesARemoteHostAndNeverThisMac() {
        #expect(BrowserHostChip.label(ref: .remote("studio"), name: "Studio") == "Studio")
        #expect(BrowserHostChip.label(ref: .local, name: "This Mac") == nil)
    }

    /// Edge: an empty or whitespace name still gets a chip (the host ref), never a blank pill.
    @Test func aBlankNameFallsBackToTheRef() {
        #expect(BrowserHostChip.label(ref: .remote("studio"), name: "  ") == "studio")
    }

    // MARK: Clear site

    @Test func theClearTargetIsTheCanonicalSiteOfAWebURL() {
        #expect(BrowserSiteClear.site(of: Self.tab("https://docs.example.co.uk/a?b=1")) == "example.co.uk")
        #expect(BrowserSiteClear.site(of: Self.tab("http://www.example.com:8080/")) == "example.com")
        #expect(BrowserSiteClear.site(of: Self.tab("http://localhost:3000/")) == "localhost")
        #expect(BrowserSiteClear.site(of: Self.tab("http://127.0.0.1:3000/")) == "localhost", "the daemon clears both")
        #expect(BrowserSiteClear.site(of: Self.tab("http://a.b.lan/")) == "a.b.lan", "the exact private host")
    }

    @Test func thereIsNoClearTargetWithoutAWebSiteOrForAnIPv6Literal() {
        #expect(BrowserSiteClear.site(of: nil) == nil)
        #expect(BrowserSiteClear.site(of: Self.tab("")) == nil)
        #expect(BrowserSiteClear.site(of: Self.tab("about:blank")) == nil)
        #expect(BrowserSiteClear.site(of: Self.tab("file:///tmp/a.html")) == nil)
        #expect(BrowserSiteClear.site(of: Self.tab("chrome://settings")) == nil)
        #expect(BrowserSiteClear.site(of: Self.tab("http://[::1]:3000/")) == nil, "the host rejects IPv6 literals")
        #expect(!BrowserSiteClear.canClear("::1") && BrowserSiteClear.canClear("a.test"))
    }

    @Test func clearingIsEnabledOnlyWithASiteAWritableHostAndNoClearRunning() {
        #expect(BrowserSiteClear.isEnabled(site: "a.test", hostReadOnly: false, isClearing: false, hasProject: true))
        #expect(!BrowserSiteClear.isEnabled(site: nil, hostReadOnly: false, isClearing: false, hasProject: true))
        #expect(!BrowserSiteClear.isEnabled(site: "a.test", hostReadOnly: true, isClearing: false, hasProject: true))
        #expect(!BrowserSiteClear.isEnabled(site: "a.test", hostReadOnly: false, isClearing: true, hasProject: true))
        #expect(!BrowserSiteClear.isEnabled(site: "a.test", hostReadOnly: false, isClearing: false, hasProject: false))
        #expect(BrowserSiteClear.isHostReadOnly(.reconnecting(attempt: 1)))
        #expect(!BrowserSiteClear.isHostReadOnly(.connected(daemonVersion: "1")))
        #expect(!BrowserSiteClear.isHostReadOnly(.connecting))
    }

    @Test func theConfirmationNamesTheSiteAndSaysCookiesAndStorageForEveryProject() {
        #expect(BrowserSiteClear.menuTitle(site: "a.test") == "Clear Cookies and Storage for a.test…")
        #expect(BrowserSiteClear.dialogTitle(site: "a.test") == "Clear cookies and storage for a.test?")
        #expect(BrowserSiteClear.clearedNotice(site: "a.test") == "Cookies and storage cleared for a.test.")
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
        #expect(BrowserAppearanceChoice.allCases.map(\.id) == ["system", "light", "dark"])
        for choice in BrowserAppearanceChoice.allCases { #expect(BrowserAppearanceChoice(choice.stored) == choice) }
    }

    // MARK: URL, empty state

    @Test func theEmptyStateShowsOnlyForABlankTabThatExists() {
        #expect(BrowserDaemonTabURL.showsEmptyState(Self.tab("")))
        #expect(BrowserDaemonTabURL.showsEmptyState(Self.tab("about:blank")))
        #expect(!BrowserDaemonTabURL.showsEmptyState(Self.tab("https://a.test/")))
        #expect(!BrowserDaemonTabURL.showsEmptyState(Self.tab("about:blank#x")))
        #expect(!BrowserDaemonTabURL.showsEmptyState(nil), "a tab the session no longer has shows nothing")
        #expect(!BrowserDaemonTabURL.showsEmptyState(Self.tab(""), overlayShowsFailure: true), "the overlay's failure wins")
    }

    @Test func aBlankTabAsksForTheAddressFocus() {
        #expect(BrowserDaemonTabURL.shouldFocusAddress(nil))
        #expect(BrowserDaemonTabURL.shouldFocusAddress(Self.tab("about:blank")))
        #expect(!BrowserDaemonTabURL.shouldFocusAddress(Self.tab("https://a.test/")))
    }

    /// Open in Safari/Default Browser never gets a remote host's loopback page (this device's port is another one).
    @Test func aRemoteHostsLocalhostIsNeverOpenedHere() {
        #expect(BrowserDaemonTabURL.external(Self.tab("http://localhost:3000/"), isRemote: true) == nil)
        #expect(BrowserDaemonTabURL.external(Self.tab("http://localhost:3000/"), isRemote: false)?.absoluteString == "http://localhost:3000/")
        #expect(BrowserDaemonTabURL.external(Self.tab("https://a.test/"), isRemote: true)?.absoluteString == "https://a.test/")
        #expect(BrowserDaemonTabURL.external(Self.tab("file:///tmp/a.html"), isRemote: false) == nil)
        #expect(BrowserDaemonTabURL.external(nil, isRemote: false) == nil)
        #expect(BrowserDaemonTabURL.page(Self.tab("")) == nil)
    }

    // MARK: History

    @Test func aStepIsPossibleOnlyWithHistoryThatWay() {
        #expect(BrowserHistoryStep.back.isPossible(in: Self.tab("https://a.test/", back: true)))
        #expect(!BrowserHistoryStep.forward.isPossible(in: Self.tab("https://a.test/", back: true)))
        #expect(BrowserHistoryStep.forward.isPossible(in: Self.tab("https://a.test/", forward: true)))
        #expect(!BrowserHistoryStep.back.isPossible(in: nil))
    }

    // MARK: Address field (#1230)

    /// Focus alone isn't typing: a focused, unedited field follows back/forward.
    @Test func aFocusedCleanFieldFollowsTheTab() {
        var field = BrowserAddressField(url: "https://a.test/")
        let followed1 = field.follow("https://b.test/", focused: true)
        #expect(followed1)
        #expect(field.text == "https://b.test/")
        #expect(!field.isEdited)
    }

    @Test func anUnfocusedFieldAlwaysFollowsEvenWithStaleText() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.text = "typed"
        let followed2 = field.follow("https://b.test/", focused: false)
        #expect(followed2)
        #expect(field.text == "https://b.test/")
        let followed3 = field.follow(nil, focused: false)
        #expect(followed3, "a blank tab empties the field")
        #expect(field.text.isEmpty)
    }

    /// Safari/Chrome: what the person typed survives the page moving under it; the next change still doesn't win.
    @Test func aFocusedEditedFieldKeepsTheTypedText() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.text = "https://typ"
        let followed4 = field.follow("https://b.test/", focused: true)
        #expect(!followed4)
        #expect(field.text == "https://typ")
        let followed5 = field.follow("https://c.test/", focused: true)
        #expect(!followed5)
        #expect(field.text == "https://typ")
        #expect(field.isEdited)
    }

    /// The person's own back/forward/reload discards the edit: the field shows the tab's URL, and the URL the step
    /// lands on follows (focused or not).
    @Test func theOwnNavigationDiscardsTheEdit() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.text = "https://typ"
        let followed6 = field.follow("https://b.test/", focused: true)
        #expect(!followed6)
        field.discardEdit(url: "https://b.test/")
        #expect(field.text == "https://b.test/", "the tab's current URL, not the stale one last shown")
        #expect(!field.isEdited)
        let followed7 = field.follow("https://a.test/", focused: true)
        #expect(followed7)
        #expect(field.text == "https://a.test/")
    }

    /// Focus loss ends the edit: refocused later, the stale text no longer holds off the tab's URL.
    @Test func losingFocusEndsTheEdit() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.text = "https://typ"
        field.focusLost()
        #expect(!field.isEdited)
        let followed8 = field.follow("https://b.test/", focused: true)
        #expect(followed8)
        #expect(field.text == "https://b.test/")
    }

    /// A submitted web address counts as shown: the URL the tab lands on (redirect) replaces it while focused.
    @Test func aSubmittedAddressIsNotAnEdit() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.text = "b.test"
        field.submitted("https://b.test/", isPath: false)
        #expect(field.text == "https://b.test/")
        #expect(!field.isEdited)
        let followed9 = field.follow("https://www.b.test/", focused: true)
        #expect(followed9)
        #expect(field.text == "https://www.b.test/")
    }

    /// #931: a submitted local path stays as typed while focused until the tab reports its `file://` URL.
    @Test func aSubmittedPathWaitsForItsFileURL() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.submitted("/tmp/a.html", isPath: true)
        let followed10 = field.follow("https://a.test/#late", focused: true)
        #expect(!followed10, "a stale web URL doesn't replace the path")
        #expect(field.text == "/tmp/a.html")
        let followed11 = field.follow("FILE:///tmp/a.html", focused: true)
        #expect(followed11)
        #expect(field.text == "FILE:///tmp/a.html")
        let followed12 = field.follow("https://b.test/", focused: true)
        #expect(followed12, "resolved: back to following")
    }

    /// Edge: unfocused, a pending path still gives way to the tab (as before #1230), and keeps waiting.
    @Test func anUnfocusedPendingPathFollowsAndKeepsWaiting() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.submitted("/tmp/a.html", isPath: true)
        let followed13 = field.follow("https://a.test/#late", focused: false)
        #expect(followed13)
        let followed14 = field.follow("https://a.test/#later", focused: true)
        #expect(!followed14, "still waiting for the file URL")
        let followed15 = field.follow("file:///tmp/a.html", focused: true)
        #expect(followed15)
    }

    /// Edge: the person's own step while a path waits drops the wait.
    @Test func theOwnNavigationDropsAPendingPath() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.submitted("/tmp/a.html", isPath: true)
        field.discardEdit(url: "https://a.test/")
        let followed16 = field.follow("https://z.test/", focused: true)
        #expect(followed16)
    }

    /// Edge: a path that never resolves (refused, already open) stops holding the field once focus goes.
    @Test func losingFocusDropsAPendingPath() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.submitted("/nope.html", isPath: true)
        field.focusLost()
        let followed = field.follow("https://b.test/", focused: true)
        #expect(followed)
        #expect(field.text == "https://b.test/")
    }

    /// Edge: typing after a path submit wins over the `file://` URL arriving; the wait is over either way.
    @Test func anEditAfterAPathSubmitBeatsItsFileURL() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.submitted("/tmp/a.html", isPath: true)
        field.text = "https://oth"
        let resolved = field.follow("file:///tmp/a.html", focused: true)
        #expect(!resolved)
        #expect(field.text == "https://oth")
        #expect(!field.awaitsFileURL)
    }

    @Test func allSelectedMeansTheWholeNonEmptyText() {
        let text = "https://a.test/"
        #expect(BrowserAddressField.selectsAll(text.startIndex..<text.endIndex, of: text))
        #expect(!BrowserAddressField.selectsAll(text.startIndex..<text.index(before: text.endIndex), of: text))
        #expect(!BrowserAddressField.selectsAll(text.endIndex..<text.endIndex, of: text), "a caret")
        #expect(!BrowserAddressField.selectsAll(nil as Range<String.Index>?, of: text))
        #expect(!BrowserAddressField.selectsAll("".startIndex..<"".endIndex, of: ""), "nothing to select")
    }

    /// Whenever the text is replaced the old selection's indices are stale: all of it stays all of the new URL (follow,
    /// own step, submit), anything else becomes a caret at the end; no selection reported stays none.
    @Test func aReplacementMovesTheSelectionOntoTheNewText() {
        var field = BrowserAddressField(url: "https://a.test/")
        field.selection = TextSelection(range: field.text.startIndex..<field.text.endIndex)
        let followed = field.follow("https://longer.test/path", focused: true)
        #expect(followed)
        #expect(BrowserAddressField.selectsAll(field.selection, of: field.text))

        field.selection = TextSelection(insertionPoint: field.text.index(after: field.text.startIndex))
        field.discardEdit(url: "https://a.test/")
        #expect(field.selection == TextSelection(insertionPoint: field.text.endIndex))

        field.text = "b.test"
        field.selection = TextSelection(insertionPoint: field.text.endIndex)
        field.submitted("https://b.test/", isPath: false)
        #expect(field.selection == TextSelection(insertionPoint: field.text.endIndex))

        var unreported = BrowserAddressField(url: "https://a.test/")
        unreported.discardEdit(url: "https://b.test/")
        #expect(unreported.selection == nil)
    }

    @Test func aWholeSelectionIsOneRangeOverAllTheText() {
        let text = "https://a.test/"
        #expect(BrowserAddressField.selectsAll(TextSelection(range: text.startIndex..<text.endIndex), of: text))
        #expect(!BrowserAddressField.selectsAll(TextSelection(insertionPoint: text.endIndex), of: text))
        #expect(!BrowserAddressField.selectsAll(nil as TextSelection?, of: text))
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
        #expect(BrowserPortsFollow.shouldFollow(isEmpty: true, popoverShown: false))
        #expect(BrowserPortsFollow.shouldFollow(isEmpty: false, popoverShown: true))
        #expect(!BrowserPortsFollow.shouldFollow(isEmpty: false, popoverShown: false))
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
}

@Suite(.timeLimit(.minutes(1))) struct BrowserRemoteOverlayTests {
    @Test func phases() {
        #expect(BrowserRemoteOverlayContent.of(phase: .idle, hasVideo: false) == .connecting)
        #expect(BrowserRemoteOverlayContent.of(phase: .attaching, hasVideo: false) == .connecting)
        #expect(BrowserRemoteOverlayContent.of(phase: .streaming, hasVideo: false) == .connecting)
        #expect(BrowserRemoteOverlayContent.of(phase: .streaming, hasVideo: true) == .none)
        #expect(BrowserRemoteOverlayContent.of(phase: .reconnecting, hasVideo: true) == .reconnecting)
        #expect(BrowserRemoteOverlayContent.of(phase: .reconnecting, hasVideo: true).title == "Reconnecting…")
        #expect(BrowserRemoteOverlayContent.of(phase: .ended(.tabGone), hasVideo: true).title == "The host closed this page.")
        #expect(BrowserRemoteOverlayContent.of(phase: .ended(.stopped), hasVideo: true).title == "The browser on the host stopped.")
        #expect(BrowserRemoteOverlayContent.of(phase: .ended(.detached), hasVideo: true).title == "This page is shown elsewhere.")
        #expect(BrowserRemoteOverlayContent.of(phase: .startTimedOut, hasVideo: true).title == "The host didn't start sending this page.")
        #expect(BrowserRemoteOverlayContent.of(phase: .failed("Nope"), hasVideo: false) == .failed("Nope"))
        #expect(BrowserRemoteOverlayContent.of(phase: .ended(.stopped), hasVideo: false).offersRetry)
        #expect(BrowserRemoteOverlayContent.of(phase: .ended(.detached), hasVideo: false).offersRetry)
        #expect(BrowserRemoteOverlayContent.of(phase: .startTimedOut, hasVideo: false).offersRetry)
        #expect(!BrowserRemoteOverlayContent.of(phase: .reconnecting, hasVideo: false).offersRetry)
        #expect(BrowserRemoteOverlayContent.none.title == nil && BrowserRemoteOverlayContent.connecting.title == nil)
    }

    @Test func onlyEndsAndFailuresAreFailures() {
        let cases: [(BrowserRemoteOverlayContent, Bool)] = [
            (.none, false), (.connecting, false), (.reconnecting, false), (.tabGone, true), (.ended("x"), true), (.failed("x"), true),
        ]
        for (content, failure) in cases { #expect(content.isFailure == failure) }
    }

    /// #418: the docked inspector's ends never say the page closed (the page above it may well stream on).
    @Test func theInspectorsEndsNameTheInspector() {
        func title(_ phase: BrowserMediaPhase) -> String? { BrowserRemoteOverlayContent.of(phase: phase, hasVideo: true, surface: .inspector).title }
        #expect(title(.ended(.tabGone)) == "The inspector closed.")
        #expect(title(.ended(.detached)) == "This inspector is shown elsewhere.")
        #expect(title(.startTimedOut) == "The host didn't start sending the inspector.")
        #expect(title(.ended(.stopped)) == "The browser on the host stopped.")
        #expect(title(.failed("Nope")) == "Nope")
        #expect(BrowserRemoteOverlayContent.of(phase: .streaming, hasVideo: true, surface: .inspector) == .none)
        #expect(BrowserRemoteOverlayContent.of(phase: .ended(.tabGone), hasVideo: true, surface: .inspector).isFailure)
    }
}

/// `.ended(.tabGone)` with the tab still in its session restarts the video, bounded; a stream resets the count.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserRemoteRestartsTests {
    /// A new viewport has no page yet: nothing to map until the view and the first frame size it.
    @Test func aNewViewportMapsNothing() {
        let viewport = BrowserRemoteViewport()
        #expect(viewport.mapping.viewSize == .zero && viewport.mapping.videoSize == .zero)
    }

    private final class Sleeps: @unchecked Sendable {
        var delays: [Duration] = []
    }

    @Test func aTabGoneWhileTheTabExistsRestartsTwiceThenStops() async {
        let sleeps = Sleeps()
        let restarts = BrowserRemoteRestarts(sleep: { @MainActor delay in sleeps.delays.append(delay) })
        var started = 0
        for _ in 0..<3 {
            restarts.phaseChanged(.ended(.tabGone), tabExists: true) { started += 1 }
            await restarts.pending?.value
        }
        #expect(started == 2 && sleeps.delays == BrowserRemoteRestarts.delays)
        // A stream that came back resets the count.
        restarts.phaseChanged(.streaming, tabExists: true) {}
        restarts.phaseChanged(.ended(.tabGone), tabExists: true) { started += 1 }
        await restarts.pending?.value
        #expect(started == 3)
    }

    @Test func aClosedTabOrOtherEndsNeverRestart() async {
        let restarts = BrowserRemoteRestarts(sleep: { _ in })
        var started = 0
        restarts.phaseChanged(.ended(.tabGone), tabExists: false) { started += 1 }
        restarts.phaseChanged(.ended(.stopped), tabExists: true) { started += 1 }
        restarts.phaseChanged(.failed("x"), tabExists: true) { started += 1 }
        #expect(restarts.pending == nil && started == 0)
    }

    @Test func cancelDropsThePendingRestart() async {
        let restarts = BrowserRemoteRestarts(sleep: { _ in try await Task.sleep(for: .seconds(30)) })
        var started = 0
        restarts.phaseChanged(.ended(.tabGone), tabExists: true) { started += 1 }
        let pending = restarts.pending
        restarts.cancel()
        await pending?.value
        #expect(started == 0 && restarts.pending == nil)
    }
}
