import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

final class FakeCenter: NotificationPosting, Sendable {
    private struct State {
        var posted: [NotificationContent] = []
        var removed: [HostSession] = []
        var pairings: [PairingNotificationContent] = []
        var removedPairings: [String] = []
        var removedHosts: [HostRef] = []
        var authorizations = 0
    }

    private let state = Mutex(State())
    var posted: [NotificationContent] { state.withLock { $0.posted } }
    var removed: [HostSession] { state.withLock { $0.removed } }
    var authorizations: Int { state.withLock { $0.authorizations } }
    var pairings: [PairingNotificationContent] { state.withLock { $0.pairings } }
    var removedPairings: [String] { state.withLock { $0.removedPairings } }
    var removedHosts: [HostRef] { state.withLock { $0.removedHosts } }

    func requestAuthorization() async { state.withLock { $0.authorizations += 1 } }
    func post(_ content: NotificationContent) async { state.withLock { $0.posted.append(content) } }
    func removeDelivered(host: HostRef, session: SessionID) async {
        state.withLock { $0.removed.append(HostSession(host: host, session: session)) }
    }
    func removeAllDelivered(host: HostRef) async { state.withLock { $0.removedHosts.append(host) } }
    func postPairing(_ content: PairingNotificationContent) async { state.withLock { $0.pairings.append(content) } }
    func removePairing(id: String) async { state.withLock { $0.removedPairings.append(id) } }
}

@MainActor @Suite struct NotificationControllerTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/", isGitRepository: false)
    static let id = SessionID(host: host, local: "s")

    static func session(status: SessionStatus = .idle, unread: Bool = false) -> [SessionID: Session] {
        [id: Session(
            id: id, projectID: project.id, name: "main", workspace: .root, status: status, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), unread: unread
        )]
    }

    @MainActor final class Rig {
        let center: FakeCenter
        let host: HostRef
        var hostName: String?
        var viewing: Set<SessionID> = []
        var marked: [SessionID] = []
        lazy var controller = NotificationController(
            center: center, host: host, hostName: { [unowned self] in hostName },
            projects: { [NotificationControllerTests.project] }, viewing: { [unowned self] in viewing },
            markSeen: { [unowned self] in marked.append($0) }
        )

        init(center: FakeCenter = FakeCenter(), host: HostRef = .local, hostName: String? = nil) {
            self.center = center
            self.host = host
            self.hostName = hostName
        }
    }

    @Test func nothingIsPostedForTheBaselineAndAWaitingTransitionPostsOnce() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        #expect(rig.center.posted.isEmpty)
        await rig.controller.sync(Self.session(status: .waiting))
        await rig.controller.sync(Self.session(status: .waiting))
        #expect(rig.center.posted.count == 1)
        #expect(rig.center.posted[0].sessionID == Self.id)
        #expect(rig.center.posted[0].title.contains("main"))
    }

    @Test func aSessionBeingViewedIsNotPostedAndItsUnreadIsClearedInstead() async {
        let rig = Rig()
        rig.viewing = [Self.id]
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.session(status: .idle, unread: true))
        #expect(rig.center.posted.isEmpty)
        #expect(rig.marked == [Self.id])
        #expect(rig.center.removed.contains(HostSession(host: .local, session: Self.id)))
    }

    @Test func aFinishedTurnInTheBackgroundPostsAndKeepsUnread() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.session(status: .idle, unread: true))
        #expect(rig.center.posted.count == 1)
        #expect(rig.marked.isEmpty)
    }

    @Test func startingToViewAnUnreadSessionClearsItAndItsDeliveredNotification() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .idle, unread: true))
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(Self.session(status: .idle, unread: true))
        #expect(rig.marked == [Self.id])
        #expect(rig.center.removed == [HostSession(host: .local, session: Self.id)])
    }

    @Test func changesWhileDisconnectedAreBaselineNotNewsAfterReconnecting() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        rig.controller.resetBaseline()
        await rig.controller.sync(Self.session(status: .waiting, unread: true))
        #expect(rig.center.posted.isEmpty)
        await rig.controller.sync(Self.session(status: .stopped))
        #expect(rig.center.posted.count == 1)
    }

    @Test func contentForEachKindIsLocalizedAndNamesTheSession() {
        let id = Self.id
        let waiting = NotificationContent.make(from: Self.notification(.waiting), host: .local, hostName: nil)
        let stopped = NotificationContent.make(
            from: SessionNotification(sessionID: id, kind: .stopped, sessionName: "main", projectName: "demo", detail: "boom"),
            host: .local, hostName: nil
        )
        #expect(waiting.title == "demo · main")
        #expect(!waiting.body.isEmpty)
        #expect(stopped.body == "boom")
    }

    // MARK: Hosts (#158)

    static let studio = HostRef.remote("h-studio")

    static func notification(_ kind: SessionNotification.Kind) -> SessionNotification {
        SessionNotification(sessionID: id, kind: kind, sessionName: "main", projectName: "demo", detail: nil)
    }

    @Test func aLimitNotificationNamesTheKindAndTheResetTime() {
        let reset = Date(timeIntervalSince1970: 1_000_000)
        let time = LimitBannerModel.absolute(reset, now: .now, locale: .autoupdatingCurrent, timeZone: .autoupdatingCurrent)
        func body(_ kind: AgentLimit.Kind?, _ resetsAt: Date?) -> String {
            let note = SessionNotification(
                sessionID: Self.id, kind: .limitReached, sessionName: "main", projectName: "demo", detail: nil,
                resetsAt: resetsAt, limitKind: kind)
            return NotificationContent.make(from: note, host: .local, hostName: nil).body
        }
        #expect(body(.session, reset) == "Session limit reached. Resets at \(time).")
        #expect(body(.weekly, reset) == "Weekly limit reached. Resets at \(time).")
        #expect(body(.session, nil) == "Session limit reached.")
        #expect(body(.weekly, nil) == "Weekly limit reached.")
        // The banner's wording for a limit of no known kind.
        #expect(body(.other, nil) == "Usage limit reached.")
        #expect(body(nil, nil) == "Usage limit reached.")
        let resetNote = NotificationContent.make(from: Self.notification(.limitReset), host: .local, hostName: nil)
        #expect(resetNote.body == "Limit reset. You can continue.")
    }

    @Test func aResetOnAnotherDayNamesTheWeekday() {
        // Sunday 2026-10-25 12:50 UTC.
        let now = Date(timeIntervalSince1970: 1_792_932_600)
        func body(_ resetsAt: Date) -> String {
            NotificationContent.limitBody(
                kind: .weekly, resetsAt: resetsAt, now: now, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!
            ).replacing("\u{202F}", with: " ")
        }
        #expect(body(now.addingTimeInterval(2 * 3600 + 10 * 60)) == "Weekly limit reached. Resets at 3:00 PM.")
        #expect(body(now.addingTimeInterval(3 * 86400 + 2 * 3600 + 10 * 60)) == "Weekly limit reached. Resets at Wed 3:00 PM.")
    }

    @Test func aRemoteHostsNotificationNamesTheHostAndThisMacsDoesNot() {
        let local = NotificationContent.make(from: Self.notification(.waiting), host: .local, hostName: nil)
        let remote = NotificationContent.make(from: Self.notification(.waiting), host: Self.studio, hostName: "Studio")
        #expect(local.title == "demo · main")
        #expect(remote.title == "Studio · demo · main")
        #expect(remote.body == local.body)
        #expect(local.host == .local)
        #expect(remote.host == Self.studio)
        #expect(remote.hostName == "Studio")
    }

    @Test func theSameSessionIDOnTwoHostsGetsTwoIdentifiers() {
        // HostIDs are derived from host names and not unique across Macs: two hosts can report the same SessionID.
        let local = NotificationContent.make(from: Self.notification(.waiting), host: .local, hostName: nil)
        let remote = NotificationContent.make(from: Self.notification(.waiting), host: Self.studio, hostName: "Studio")
        #expect(local.sessionID == remote.sessionID)
        #expect(local.identifier != remote.identifier)
        #expect(local.identifier == "local|h:s")
        #expect(remote.identifier == "remote:h-studio|h:s")
        // Never a pairing's identifier.
        #expect(!local.identifier.hasPrefix("pairing-"))
    }

    @Test func thisMacAlsoOwnsThePreUpgradeBareIdentifierAndARemoteDoesNot() {
        // Removed when read, and replaced when This Mac posts again (no duplicate next to an old-format one).
        #expect(NotificationContent.deliveredIdentifiers(host: .local, session: Self.id) == ["local|h:s", "h:s"])
        #expect(NotificationContent.deliveredIdentifiers(host: Self.studio, session: Self.id) == ["remote:h-studio|h:s"])
    }

    @Test func aHostsIdentifiersAreTellableFromEveryOthers() {
        #expect(NotificationContent.isIdentifier("remote:h-studio|h:s", of: Self.studio))
        #expect(!NotificationContent.isIdentifier("remote:h-studio2|h:s", of: Self.studio))
        #expect(!NotificationContent.isIdentifier("local|h:s", of: Self.studio))
        #expect(!NotificationContent.isIdentifier("h:s", of: Self.studio))
        #expect(!NotificationContent.isIdentifier("pairing-p1", of: Self.studio))
    }

    @Test func aClickRoundTripsTheHostAndSession() {
        let remote = NotificationContent.make(from: Self.notification(.waiting), host: Self.studio, hostName: "Studio")
        #expect(NotificationClick(userInfo: remote.userInfo) == .session(HostSession(host: Self.studio, session: Self.id)))
        let local = NotificationContent.make(from: Self.notification(.finished), host: .local, hostName: nil)
        #expect(NotificationClick(userInfo: local.userInfo) == .session(HostSession(host: .local, session: Self.id)))
    }

    @Test func aNotificationFromAnOlderBuildWithoutAHostIsThisMacs() {
        #expect(NotificationClick(userInfo: ["session": "h:s"]) == .session(HostSession(host: .local, session: Self.id)))
        #expect(
            NotificationClick(userInfo: ["session": "h:s", "host": "garbled"])
                == .session(HostSession(host: .local, session: Self.id))
        )
        #expect(NotificationClick(userInfo: ["session": "h:s", "host": 7]) == .session(HostSession(host: .local, session: Self.id)))
    }

    @Test func aPairingClickIsNeverASessionClick() {
        let pairing = PairingNotificationContent.make(from: PairingInfo(id: "p1", code: "123456", deviceName: "Phone", expiresAt: .distantFuture))
        #expect(NotificationClick(userInfo: pairing.userInfo) == .pairing("p1"))
        // Even with a session key next to it.
        #expect(NotificationClick(userInfo: ["pairing": "p1", "session": "h:s"]) == .pairing("p1"))
    }

    @Test func aClickWithoutASessionOrPairingIsIgnored() {
        #expect(NotificationClick(userInfo: [:]) == nil)
        #expect(NotificationClick(userInfo: ["session": "not an id"]) == nil)
        #expect(NotificationClick(userInfo: ["host": "local"]) == nil)
    }

    @Test func aRemoteControllerPostsWithItsHostAndReadsWithIt() async {
        let rig = Rig(host: Self.studio, hostName: "Studio")
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.session(status: .waiting))
        #expect(rig.center.posted.map(\.host) == [Self.studio])
        #expect(rig.center.posted.first?.title == "Studio · demo · main")
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(Self.session(status: .waiting))
        #expect(rig.center.removed == [HostSession(host: Self.studio, session: Self.id)])
    }

    @Test func aRenamedHostIsNamedByItsCurrentName() async {
        let rig = Rig(host: Self.studio, hostName: "Studio")
        await rig.controller.sync(Self.session(status: .running))
        rig.hostName = "Attic"
        await rig.controller.sync(Self.session(status: .waiting))
        #expect(rig.center.posted.first?.title == "Attic · demo · main")
    }
}
