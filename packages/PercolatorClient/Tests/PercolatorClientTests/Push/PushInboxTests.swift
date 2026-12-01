import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// What the notification service extension and the app's clear handler do with a relay push (#1129, ADR 0033).
@Suite(.timeLimit(.minutes(1))) struct PushInboxTests {
    static let keyA = Data(repeating: 1, count: 32)
    static let keyB = Data(repeating: 2, count: 32)
    static let device = "dev-1"
    static let now = Date(timeIntervalSince1970: 100_000)
    static let session = SessionID(host: HostID(rawValue: "mac"), local: "s1")

    static func alert(
        kind: NotificationKind = .finished, approval: HostNotificationApproval? = nil, sentAt: Date = now, subtitle: String? = nil
    ) -> PushAlert {
        PushAlert(
            hostID: "mac", hostName: "Studio", sessionID: session, notificationID: "n1", kind: kind, title: "Studio · demo",
            body: "Finished.", subtitle: subtitle, approval: approval, needsYouCount: 3, sentAt: sentAt)
    }

    static func sealed(_ value: some Encodable, key: Data = keyA, device: String = device) throws -> String {
        try PushSeal.seal(PercolatorJSON.encoder().encode(value), key: key, deviceID: device).base64EncodedString()
    }

    static func inbox(settings: PushSettings = PushSettings(), deviceID: String? = device) -> PushInbox {
        PushInbox(hosts: [PushInbox.Host(id: "h-a", key: keyA), PushInbox.Host(id: "h-b", key: keyB)], deviceID: deviceID, settings: settings)
    }

    // MARK: Open

    @Test func aGoodAlertOpensWithTheKeyOfItsHost() throws {
        let payload = try Self.sealed(Self.alert(), key: Self.keyB)
        let notice = try #require(Self.inbox().alert(payload: payload, now: Self.now).notice)
        #expect(notice.host == "h-b")
        #expect(notice.alert == Self.alert())
        #expect(notice.title == "Studio · demo")
        #expect(notice.body == "Finished.")
        #expect(notice.subtitle == nil)
        #expect(notice.threadIdentifier == Self.session.description)
        #expect(notice.categoryIdentifier == nil)
        #expect(notice.level == .active)
        #expect(notice.userInfo == [
            "host": "remote:h-b", "session": Self.session.description, "notification": "n1",
        ])
    }

    @Test func theWrongKeyOrDeviceIDOrGarbageIsDropped() throws {
        let otherKey = try Self.sealed(Self.alert(), key: Data(repeating: 9, count: 32))
        #expect(Self.inbox().alert(payload: otherKey, now: Self.now) == .drop(.unknownHost))
        let otherDevice = try Self.sealed(Self.alert(), device: "dev-2")
        #expect(Self.inbox().alert(payload: otherDevice, now: Self.now) == .drop(.unknownHost))
        #expect(Self.inbox().alert(payload: "%%%", now: Self.now) == .drop(.unreadable))
        #expect(Self.inbox().alert(payload: nil, now: Self.now) == .drop(.unreadable))
        let good = try Self.sealed(Self.alert())
        #expect(Self.inbox(deviceID: nil).alert(payload: good, now: Self.now) == .drop(.notRegistered))
        let notJSON = try PushSeal.seal(Data("nope".utf8), key: Self.keyA, deviceID: Self.device).base64EncodedString()
        #expect(Self.inbox().alert(payload: notJSON, now: Self.now) == .drop(.unreadable))
    }

    /// A host removed on the phone has no key any more: what it still sends never opens.
    @Test func aRemovedHostsPushIsDropped() throws {
        let payload = try Self.sealed(Self.alert(), key: Self.keyB)
        let without = PushInbox(hosts: [PushInbox.Host(id: "h-a", key: Self.keyA)], deviceID: Self.device, settings: PushSettings())
        #expect(without.alert(payload: payload, now: Self.now) == .drop(.unknownHost))
    }

    @Test func anotherVersionIsDropped() throws {
        var alert = Self.alert()
        alert.v = 2
        #expect(Self.inbox().alert(payload: try Self.sealed(alert), now: Self.now) == .drop(.unsupportedVersion))
    }

    @Test func anAlertOlderThanAnHourIsDropped() throws {
        let edge = try Self.sealed(Self.alert(sentAt: Self.now.addingTimeInterval(-3600)))
        #expect(Self.inbox().alert(payload: edge, now: Self.now).notice != nil)
        let stale = try Self.sealed(Self.alert(sentAt: Self.now.addingTimeInterval(-3601)))
        #expect(Self.inbox().alert(payload: stale, now: Self.now) == .drop(.stale))
        // A host clock ahead of the phone's is not stale.
        let ahead = try Self.sealed(Self.alert(sentAt: Self.now.addingTimeInterval(600)))
        #expect(Self.inbox().alert(payload: ahead, now: Self.now).notice != nil)
    }

    // MARK: Filters

    @Test func theMasterSwitchKindGroupsAndMutesFilter() throws {
        let finished = try Self.sealed(Self.alert())
        #expect(Self.inbox(settings: PushSettings(enabled: false)).alert(payload: finished, now: Self.now) == .drop(.disabled))
        #expect(Self.inbox(settings: PushSettings(groups: [.needsYou])).alert(payload: finished, now: Self.now) == .drop(.kindOff))
        let terminal = try Self.sealed(Self.alert(kind: .terminal))
        #expect(Self.inbox().alert(payload: terminal, now: Self.now) == .drop(.kindOff))
        #expect(Self.inbox(settings: PushSettings(groups: [.terminal])).alert(payload: terminal, now: Self.now).notice != nil)
        #expect(Self.inbox(settings: PushSettings(mutedHosts: ["h-a"])).alert(payload: finished, now: Self.now) == .drop(.muted))
        #expect(Self.inbox(settings: PushSettings(mutedHosts: ["h-b"])).alert(payload: finished, now: Self.now).notice != nil)
    }

    /// #1131: a test push shows whatever groups are on (no group holds it); the master switch and mute still apply.
    @Test func aTestPushIgnoresKindGroupsButNotMuteAndHasNoSession() throws {
        let test = PushAlert(
            hostID: "mac", hostName: "Studio", sessionID: nil, notificationID: "t1", kind: .test, title: "Test notification from Studio",
            body: "b", needsYouCount: 0, sentAt: Self.now)
        let payload = try Self.sealed(test)
        let notice = try #require(Self.inbox(settings: PushSettings(groups: [])).alert(payload: payload, now: Self.now).notice)
        #expect(notice.userInfo == ["host": "remote:h-a", "notification": "t1"])
        #expect(notice.threadIdentifier == "test")
        #expect(notice.categoryIdentifier == nil)
        #expect(notice.level == .active)
        #expect(Self.inbox(settings: PushSettings(mutedHosts: ["h-a"])).alert(payload: payload, now: Self.now) == .drop(.muted))
        #expect(Self.inbox(settings: PushSettings(enabled: false)).alert(payload: payload, now: Self.now) == .drop(.disabled))
    }

    // MARK: Presentation

    @Test func anApprovalCarriesItsCategoryLevelAndAnswerIDs() throws {
        let agent = AgentID(host: HostID(rawValue: "mac"), local: "a1")
        let payload = try Self.sealed(Self.alert(kind: .waiting, approval: HostNotificationApproval(agent: agent, request: "r1")))
        let notice = try #require(Self.inbox().alert(payload: payload, now: Self.now).notice)
        #expect(notice.categoryIdentifier == PushNotice.approvalCategory)
        #expect(notice.level == .timeSensitive)
        #expect(notice.userInfo["agent"] == agent.description)
        #expect(notice.userInfo["request"] == "r1")
    }

    @Test func eachKindHasItsCategoryAndLevel() throws {
        func notice(_ kind: NotificationKind) throws -> PushNotice {
            let settings = PushSettings(groups: Set(NotificationKindGroup.allCases))
            return try #require(Self.inbox(settings: settings).alert(payload: try Self.sealed(Self.alert(kind: kind)), now: Self.now).notice)
        }
        #expect(try notice(.waiting).categoryIdentifier == PushNotice.questionCategory)
        #expect(try notice(.waiting).level == .timeSensitive)
        #expect(try notice(.browserApproval).categoryIdentifier == nil)
        #expect(try notice(.browserApproval).level == .timeSensitive)
        #expect(try notice(.terminal).level == .passive)
        #expect(try notice(.limitReached).level == .active)
        #expect(try notice(.reportedBlocked).categoryIdentifier == nil)
    }

    @Test func aTerminalSubtitleIsKept() throws {
        let payload = try Self.sealed(Self.alert(kind: .terminal, subtitle: "zsh · ~/src"))
        let notice = try #require(Self.inbox(settings: PushSettings(groups: [.terminal])).alert(payload: payload, now: Self.now).notice)
        #expect(notice.subtitle == "zsh · ~/src")
    }

    // MARK: Clear

    @Test func aClearOpensWithItsHostsKey() throws {
        let clear = PushClear(hostID: "mac", notificationIDs: ["n1", "n2"], needsYouCount: 1)
        let opened = try #require(Self.inbox().clear(payload: try Self.sealed(clear, key: Self.keyB)))
        #expect(opened.host == "h-b")
        #expect(opened.clear == clear)
        #expect(Self.inbox().clear(payload: try Self.sealed(clear, key: Data(repeating: 7, count: 32))) == nil)
        #expect(Self.inbox(deviceID: nil).clear(payload: try Self.sealed(clear)) == nil)
        var newer = clear
        newer.v = 2
        #expect(Self.inbox().clear(payload: try Self.sealed(newer)) == nil)
        #expect(Self.inbox().clear(payload: nil) == nil)
    }

    /// A clear works even with push turned off since: it only removes.
    @Test func aClearOpensWhilePushIsOff() throws {
        let clear = PushClear(hostID: "mac", notificationIDs: ["n1"], needsYouCount: 0)
        #expect(Self.inbox(settings: PushSettings(enabled: false)).clear(payload: try Self.sealed(clear)) != nil)
    }

    @Test func aClearRemovesThatHostsNotificationsByIDAndByCollapseTag() {
        let clear = PushClear(hostID: "mac", notificationIDs: ["n1", "n2"], needsYouCount: 0)
        let delivered: [PushInbox.Delivered] = [
            .init(identifier: "x1", userInfo: ["host": "remote:h-a", "notification": "n1"]),
            .init(identifier: "x2", userInfo: ["host": "remote:h-b", "notification": "n1"]),
            .init(identifier: "x3", userInfo: ["host": "remote:h-a", "notification": "n3"]),
            .init(identifier: "x4", userInfo: ["host": "remote:h-a"]),
            .init(identifier: "x5", userInfo: [:]),
        ]
        let ids = PushInbox.identifiers(clearing: clear, host: "h-a", key: Self.keyA, delivered: delivered)
        let tags = ["n1", "n2"].map { PushSeal.tag("collapse", $0, key: Self.keyA) }
        #expect(ids == ["x1"] + tags)
    }

    @Test func theAlertPayloadIsReadFromTheRelaysKey() {
        #expect(PushInbox.payload(in: ["aps": ["mutable-content": 1], "p": "abc"]) == "abc")
        #expect(PushInbox.payload(in: ["p": 3]) == nil)
        #expect(PushInbox.payload(in: [:]) == nil)
    }

    // MARK: Loading

    @Test func loadReadsKeysOfKnownHostsAndTheStoredDeviceID() throws {
        let secrets = InMemorySecretStore()
        try secrets.set(Self.keyA, for: PushHostKeys.account("h-a"))
        try secrets.set(Data([1, 2]), for: PushHostKeys.account("h-c"))
        let credentials = PushRelayCredentials(
            relay: PushRelay.defaultOrigin, id: Self.device, secret: "s", topic: "t", sandbox: true, token: "ab",
            registeredAt: Self.now)
        try secrets.set(JSONEncoder().encode(credentials), for: PushRelayRegistration.account)
        let inbox = PushInbox.load(hostIDs: ["h-a", "h-b", "h-c"], secrets: secrets, settings: PushSettings())
        #expect(inbox.hosts == [PushInbox.Host(id: "h-a", key: Self.keyA)])
        #expect(inbox.deviceID == Self.device)
        #expect(PushInbox.load(hostIDs: [], secrets: InMemorySecretStore(), settings: PushSettings()).deviceID == nil)
    }

    @MainActor @Test func loadFromStorageReadsThePairedHostsAndSettings() throws {
        let directory = HostFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let storage = HostStorage(registryFile: directory.appending(path: "hosts.json"), secrets: secrets)
        let registry = storage.makeRegistry()
        let a = try registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try registry.add(name: "B", url: HostFixtures.url("b"))
        try secrets.set(Self.keyA, for: PushHostKeys.account(a.id))
        try secrets.set(Self.keyB, for: PushHostKeys.account(b.id))
        let defaults = PushBadgeCountsTests.defaults()
        defaults.set(try JSONEncoder().encode(PushSettings(mutedHosts: [b.id])), forKey: PushSettingsStore.key)
        let inbox = PushInbox.load(storage: storage, defaults: defaults)
        #expect(inbox.hosts == [PushInbox.Host(id: a.id, key: Self.keyA), PushInbox.Host(id: b.id, key: Self.keyB)])
        #expect(inbox.settings.mutedHosts == [b.id])
        // Removed on the phone: its key goes, so it's no longer a candidate.
        try registry.remove(b.id)
        #expect(PushInbox.load(storage: storage, defaults: defaults).hosts == [PushInbox.Host(id: a.id, key: Self.keyA)])
        #expect(HostRegistry.storedIDs(file: directory.appending(path: "missing.json")).isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1))) struct PushBadgeCountsTests {
    static let t0 = Date(timeIntervalSince1970: 10_000)

    static func defaults() -> UserDefaults {
        let name = "PushBadgeCountsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func theBadgeIsTheSumAcrossHosts() {
        let defaults = Self.defaults()
        let counts = PushBadgeCounts(defaults: defaults)
        #expect(counts.total == 0)
        counts.set(2, host: "h-a", now: Self.t0)
        counts.record(3, host: "h-b", sentAt: Self.t0)
        #expect(counts.total == 5)
        counts.set(0, host: "h-a", now: Self.t0)
        #expect(counts.total == 3)
        #expect(counts.counts == ["h-b": 3])
        // Another process (the extension) reads the same store.
        #expect(PushBadgeCounts(defaults: defaults).total == 3)
    }

    /// Review fix: a delayed (low-priority) clear older than a shown alert never lowers its count.
    @Test func anOlderPushNeverOverwritesANewerCount() {
        let counts = PushBadgeCounts(defaults: Self.defaults())
        counts.record(1, host: "h-a", sentAt: Self.t0.addingTimeInterval(10))
        counts.record(0, host: "h-a", sentAt: Self.t0)
        #expect(counts.counts == ["h-a": 1])
        counts.record(0, host: "h-a", sentAt: Self.t0.addingTimeInterval(20))
        #expect(counts.counts.isEmpty)
        // A zero keeps its time: an alert sent before it stays ignored.
        counts.record(4, host: "h-a", sentAt: Self.t0.addingTimeInterval(15))
        #expect(counts.counts.isEmpty)
        // A clear from an older host (no `sentAt`) applies, keeping the stored time.
        counts.record(2, host: "h-a", sentAt: nil)
        #expect(counts.counts == ["h-a": 2])
        counts.record(5, host: "h-a", sentAt: Self.t0.addingTimeInterval(15))
        #expect(counts.counts == ["h-a": 2])
    }

    /// The connected app's live count always applies and outranks pushes sent before it.
    @Test func aLiveCountWinsAndOrdersLaterPushes() {
        let counts = PushBadgeCounts(defaults: Self.defaults())
        counts.record(3, host: "h-a", sentAt: Self.t0.addingTimeInterval(100))
        // Even with the phone's clock behind the host's.
        counts.set(1, host: "h-a", now: Self.t0)
        #expect(counts.counts == ["h-a": 1])
        counts.record(7, host: "h-a", sentAt: Self.t0.addingTimeInterval(50))
        #expect(counts.counts == ["h-a": 1])
        counts.record(2, host: "h-a", sentAt: Self.t0.addingTimeInterval(101))
        #expect(counts.counts == ["h-a": 2])
    }

    /// Review fix: each host has its own key, so two processes writing different hosts never drop each other's.
    @Test func writersOfDifferentHostsNeverClobber() {
        let defaults = Self.defaults()
        let app = PushBadgeCounts(defaults: defaults)
        let notify = PushBadgeCounts(defaults: defaults)
        app.set(1, host: "h-a", now: Self.t0)
        notify.record(2, host: "h-b", sentAt: Self.t0)
        app.prune(keeping: ["h-a", "h-b"])
        app.set(1, host: "h-a", now: Self.t0)
        #expect(notify.counts == ["h-a": 1, "h-b": 2])
    }

    @Test func aRemovedHostsCountIsDropped() {
        let counts = PushBadgeCounts(defaults: Self.defaults())
        counts.set(2, host: "h-a", now: Self.t0)
        counts.set(4, host: "h-b", now: Self.t0)
        counts.remove(host: "h-b")
        #expect(counts.total == 2)
        counts.set(1, host: "h-c", now: Self.t0)
        counts.prune(keeping: ["h-c"])
        #expect(counts.counts == ["h-c": 1])
    }

    @Test func negativeOrMalformedCountsReadAsNone() {
        let defaults = Self.defaults()
        defaults.set(["count": -4, "at": 1.0] as [String: Any], forKey: PushBadgeCounts.key("h-a"))
        defaults.set(["count": "x"] as [String: Any], forKey: PushBadgeCounts.key("h-b"))
        defaults.set(["count": 2, "at": 1.0] as [String: Any], forKey: PushBadgeCounts.key("h-c"))
        defaults.set("junk", forKey: PushBadgeCounts.key("h-d"))
        defaults.set(9, forKey: "PercolatorSomethingElse")
        #expect(PushBadgeCounts(defaults: defaults).counts == ["h-c": 2])
        #expect(PushBadgeCounts(defaults: nil).total == 0)
        PushBadgeCounts(defaults: nil).set(3, host: "h-a", now: Self.t0)
    }
}
