import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing

@Suite(.timeLimit(.minutes(1))) struct PersonApprovalNoticesTests {
    typealias A = PersonApprovalFixtures
    static let studio = HostRef.remote("studio")

    @Test func theActiveWindowsHostIsVisibleWhenItCanPresentOrAlreadyPresents() {
        let pending: [HostRef: [PersonApprovalRequest]] = [.local: [A.request("a")], Self.studio: [A.request("b")]]
        let free = [PersonApprovalWindow(host: .local, active: true, eligible: true)]
        #expect(PersonApprovalNotices.visibleHosts(windows: free, appActive: true, pending: pending) == [.local])
        let presenting = [PersonApprovalWindow(host: .local, active: true, eligible: false, presenting: "a")]
        #expect(PersonApprovalNotices.visibleHosts(windows: presenting, appActive: true, pending: pending) == [.local])
    }

    @Test func nothingIsVisibleInTheBackgroundBehindAnotherSheetOrInAnInactiveWindow() {
        let pending: [HostRef: [PersonApprovalRequest]] = [.local: [A.request("a")]]
        let free = [PersonApprovalWindow(host: .local, active: true, eligible: true)]
        #expect(PersonApprovalNotices.visibleHosts(windows: free, appActive: false, pending: pending).isEmpty)
        let busy = [PersonApprovalWindow(host: .local, active: true, eligible: false)]
        #expect(PersonApprovalNotices.visibleHosts(windows: busy, appActive: true, pending: pending).isEmpty)
        let inactive = [PersonApprovalWindow(host: .local, active: false, eligible: true, presenting: "a")]
        #expect(PersonApprovalNotices.visibleHosts(windows: inactive, appActive: true, pending: pending).isEmpty)
        // Presenting a request that is no longer pending (resolved meanwhile) while busy: not visible.
        let stale = [PersonApprovalWindow(host: .local, active: true, eligible: false, presenting: "gone")]
        #expect(PersonApprovalNotices.visibleHosts(windows: stale, appActive: true, pending: pending).isEmpty)
    }

    /// iOS (#1141): one active scene that can present a sheet shows one remote host; only that host's requests are
    /// visible, another paired host's still need the notification.
    @Test func anIPhoneSceneMakesOnlyItsShownHostVisible() {
        let studio = HostRef.remote("studio")
        let laptop = HostRef.remote("laptop")
        let pending: [HostRef: [PersonApprovalRequest]] = [studio: [A.request("a")], laptop: [A.request("b")]]
        let scene = [PersonApprovalWindow(host: studio, active: true, eligible: true)]
        #expect(PersonApprovalNotices.visibleHosts(windows: scene, appActive: true, pending: pending) == [studio])
        // Its palette (or Settings) is up: not eligible, nothing presented yet: the notification stays the way to answer.
        let busy = [PersonApprovalWindow(host: studio, active: true, eligible: false)]
        #expect(PersonApprovalNotices.visibleHosts(windows: busy, appActive: true, pending: pending).isEmpty)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct PersonApprovalNotifierTests {
    typealias A = PersonApprovalFixtures
    static let studio = HostRef.remote("studio")

    private func identifier(_ host: HostRef, _ id: String) -> String {
        PersonApprovalNotificationContent.identifier(host: host, id: id)
    }

    @Test func aHiddenRequestIsPostedOnceWithTheHostName() async throws {
        let center = FakeCenter()
        let notifier = PersonApprovalNotifier(center: center)
        let pending: [HostRef: [PersonApprovalRequest]] = [Self.studio: [A.request("a")]]
        await notifier.update(pending: pending, hostNames: [Self.studio: "Studio"], visible: [])
        await notifier.update(pending: pending, hostNames: [Self.studio: "Studio"], visible: [])
        try #require(center.personApprovals.count == 1)
        let content = center.personApprovals[0]
        #expect(content.identifier == "remote:studio|person|a")
        #expect(content.subtitle == "Studio")
        #expect(content.title == "Approval needed: Change remote access")
        #expect(content.body == "Asked from a program on this Mac, outside the Percolator app. Open Percolator to answer.")
        #expect(content.userInfo == [NotificationClick.personApprovalKey: "a", NotificationClick.hostKey: "remote:studio", "live": "person"])
        #expect(NotificationContent.isIdentifier(content.identifier, of: Self.studio))
    }

    @Test func aSwappedInCentreGetsLaterPostsAndTheNullCentrePostsNothing() async {
        let notifier = PersonApprovalNotifier()
        await notifier.update(pending: [.local: [A.request("a")]], hostNames: [:], visible: [])
        let center = FakeCenter()
        notifier.useCenter(center)
        await notifier.update(pending: [.local: [A.request("a"), A.request("b")]], hostNames: [:], visible: [])
        #expect(center.personApprovals.map(\.id) == ["b"])
        await NullNotificationCenter().postPersonApproval(center.personApprovals[0])
    }

    @Test func aVisibleHostsRequestIsNotPosted() async {
        let center = FakeCenter()
        let notifier = PersonApprovalNotifier(center: center)
        await notifier.update(pending: [.local: [A.request("a")]], hostNames: [:], visible: [.local])
        #expect(center.personApprovals.isEmpty)
        #expect(center.removedIdentifiers.isEmpty)
    }

    @Test func aResolvedRequestIsRemoved() async {
        let center = FakeCenter()
        let notifier = PersonApprovalNotifier(center: center)
        await notifier.update(pending: [.local: [A.request("a"), A.request("b")]], hostNames: [:], visible: [])
        await notifier.update(pending: [.local: [A.request("b")]], hostNames: [:], visible: [])
        #expect(center.removedIdentifiers == [[identifier(.local, "a")]])
        #expect(center.personApprovals.map(\.id) == ["a", "b"])
    }

    /// A reconnect empties the list until the Welcome's replay: a request still pending is posted again, never lost.
    @Test func aRequestAReconnectReplaysIsPostedAgain() async {
        let center = FakeCenter()
        let notifier = PersonApprovalNotifier(center: center)
        await notifier.update(pending: [.local: [A.request("b")]], hostNames: [:], visible: [])
        await notifier.update(pending: [:], hostNames: [:], visible: [])
        await notifier.update(pending: [.local: [A.request("b")]], hostNames: [:], visible: [])
        #expect(center.personApprovals.map(\.id) == ["b", "b"])
        #expect(center.removedIdentifiers == [[identifier(.local, "b")]])
    }

    @Test func aDeliveredNotificationGoesOnceItsHostIsVisible() async {
        let center = FakeCenter()
        let notifier = PersonApprovalNotifier(center: center)
        await notifier.update(pending: [.local: [A.request("a")]], hostNames: [:], visible: [])
        await notifier.update(pending: [.local: [A.request("a")]], hostNames: [:], visible: [.local])
        #expect(center.removedIdentifiers == [[identifier(.local, "a")]])
        // Hidden again: not re-posted.
        await notifier.update(pending: [.local: [A.request("a")]], hostNames: [:], visible: [])
        #expect(center.personApprovals.count == 1)
    }

    @Test func eachHostsRequestsAreTrackedApart() async {
        let center = FakeCenter()
        let notifier = PersonApprovalNotifier(center: center)
        await notifier.update(
            pending: [.local: [A.request("a")], Self.studio: [A.request("a")]], hostNames: [Self.studio: "Studio"], visible: [.local])
        #expect(center.personApprovals.map(\.host) == [Self.studio])
        // A removed host takes its delivered notification with it.
        await notifier.update(pending: [.local: [A.request("a")]], hostNames: [:], visible: [.local])
        #expect(center.removedIdentifiers == [[identifier(Self.studio, "a")]])
    }

    @Test func aPersonApprovalClickNamesItsHost() {
        let info: [AnyHashable: Any] = [NotificationClick.personApprovalKey: "a", NotificationClick.hostKey: "remote:studio"]
        #expect(NotificationClick(userInfo: info) == .personApproval(Self.studio))
        #expect(NotificationClick(userInfo: [NotificationClick.personApprovalKey: "a"]) == nil)
        #expect(NotificationClick(userInfo: [NotificationClick.personApprovalKey: "a", NotificationClick.hostKey: "bogus"]) == nil)
    }
}
