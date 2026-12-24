import Foundation
import PercolatorProtocol

/// What the phone does with a relay push (#1129, ADR 0033): the notification service extension opens an alert and
/// decides what shows; the app opens a silent clear. Pure (keys, relay id and settings passed in), so package tests
/// cover every case. Read `docs/internals/push.md` Phone side before changing what drops or what a notice carries.
///
/// The host id is inside the ciphertext (the relay sees none) and is the daemon's `HostID`, not unique across Macs: the
/// host is the one paired host whose key opens the payload (AES-GCM authenticates), never the payload's `hostID`.
public struct PushInbox: Sendable {
    /// A paired host and its push key (`PushHostKeys`).
    public struct Host: Equatable, Sendable {
        /// `RemoteHost.id` on this phone.
        public var id: String
        public var key: Data

        public init(id: String, key: Data) {
            self.id = id
            self.key = key
        }
    }

    /// Why nothing shows.
    public enum Drop: Error, Equatable, Sendable {
        /// No payload, not base64, or not an alert once opened.
        case unreadable
        /// This phone has no relay id (nothing can be addressed to it).
        case notRegistered
        /// No paired host's key opens it: an unknown host, or one removed from this phone.
        case unknownHost
        /// A payload format this build doesn't know (`v`).
        case unsupportedVersion
        /// Push is off on this phone.
        case disabled
        /// The person turned this kind's group off.
        case kindOff
        /// The person muted this host.
        case muted
        /// Sent more than `maxAge` ago.
        case stale
    }

    public enum Outcome: Equatable, Sendable {
        case show(PushNotice)
        case drop(Drop)

        public var notice: PushNotice? {
            if case .show(let notice) = self { notice } else { nil }
        }
    }

    /// A delivered notification, as the system lists it.
    public struct Delivered: @unchecked Sendable {
        public var identifier: String
        public var userInfo: [AnyHashable: Any]

        public init(identifier: String, userInfo: [AnyHashable: Any]) {
            self.identifier = identifier
            self.userInfo = userInfo
        }
    }

    /// An alert older than this shows nothing (the relay's APNs expiry is the same hour).
    public static let maxAge: TimeInterval = 3600
    /// The relay's APNs body key holding the base64 sealed payload (`{aps, p}`).
    public static let payloadKey = "p"

    public let hosts: [Host]
    /// The relay device id this phone registered (the seal's AAD).
    public let deviceID: String?
    public let settings: PushSettings

    public init(hosts: [Host], deviceID: String?, settings: PushSettings) {
        self.hosts = hosts
        self.deviceID = deviceID
        self.settings = settings
    }

    /// The inbox of these paired hosts: their usable keys (a host without one is left out) and the stored relay id.
    public static func load(hostIDs: [String], secrets: any SecretStore, settings: PushSettings) -> PushInbox {
        let keys = PushHostKeys(secrets: secrets)
        let hosts = hostIDs.compactMap { id in (try? keys.existing(for: id)).flatMap { $0 }.map { Host(id: id, key: $0) } }
        let deviceID = (try? secrets.get(PushRelayRegistration.account))
            .flatMap { $0 }
            .flatMap { try? JSONDecoder().decode(PushRelayCredentials.self, from: $0) }
            .map(\.id)
            .flatMap { PushRelay.isDeviceID($0) ? $0 : nil }
        return PushInbox(hosts: hosts, deviceID: deviceID, settings: settings)
    }

    /// The inbox of the hosts paired in `storage` with the settings in `defaults` (the extension and the app's clear).
    public static func load(storage: HostStorage, defaults: UserDefaults?) -> PushInbox {
        load(
            hostIDs: HostRegistry.storedIDs(file: storage.registryFile), secrets: storage.secrets,
            settings: PushSettingsStore.read(from: defaults))
    }

    /// The sealed payload of a relay push's userInfo.
    public static func payload(in userInfo: [AnyHashable: Any]) -> String? {
        userInfo[payloadKey] as? String
    }

    // MARK: Alerts

    public func alert(payload: String?, now: Date) -> Outcome {
        let opened: (host: Host, json: Data)
        switch open(payload) {
        case .success(let value): opened = value
        case .failure(let drop): return .drop(drop)
        }
        guard let version = Self.version(of: opened.json) else { return .drop(.unreadable) }
        guard version == 1 else { return .drop(.unsupportedVersion) }
        guard let alert = try? PercolatorJSON.decoder().decode(PushAlert.self, from: opened.json) else { return .drop(.unreadable) }
        guard settings.enabled else { return .drop(.disabled) }
        // A test push (#1131) is never filtered by kind group: it checks that pushes arrive at all.
        guard alert.kind == .test || settings.kinds.contains(alert.kind) else { return .drop(.kindOff) }
        guard !settings.mutedHosts.contains(opened.host.id) else { return .drop(.muted) }
        guard now.timeIntervalSince(alert.sentAt) <= Self.maxAge else { return .drop(.stale) }
        return .show(PushNotice(host: opened.host.id, alert: alert))
    }

    // MARK: Clears

    /// The clear and the host whose key opened it; nil when nothing opens or it isn't a `v` 1 clear. Not filtered by the
    /// settings: a clear only removes.
    public func clear(payload: String?) -> (host: String, clear: PushClear)? {
        guard case .success(let opened) = open(payload), Self.version(of: opened.json) == 1,
              let clear = try? PercolatorJSON.decoder().decode(PushClear.self, from: opened.json) else { return nil }
        return (opened.host.id, clear)
    }

    /// The delivered notifications `clear` removes: that host's whose `notification` id it names, plus the request ids
    /// the relay gave them (`apns-collapse-id` = the collapse tag, which becomes the request's identifier).
    public static func identifiers(clearing clear: PushClear, host: String, key: Data, delivered: [Delivered]) -> [String] {
        let ids = Set(clear.notificationIDs)
        let hostRef = PushNotice.hostValue(host)
        let matched = delivered.filter {
            $0.userInfo[PushNotice.hostKey] as? String == hostRef
                && ($0.userInfo[PushNotice.notificationKey] as? String).map(ids.contains) == true
        }.map(\.identifier)
        let tags = clear.notificationIDs.map { PushSeal.tag("collapse", $0, key: key) }
        var seen = Set<String>()
        return (matched + tags).filter { seen.insert($0).inserted }
    }

    // MARK: Opening

    private func open(_ payload: String?) -> Result<(host: Host, json: Data), Drop> {
        guard let payload, let sealed = Data(base64Encoded: payload) else { return .failure(.unreadable) }
        guard let deviceID else { return .failure(.notRegistered) }
        for host in hosts {
            if let json = try? PushSeal.open(sealed, key: host.key, deviceID: deviceID) { return .success((host, json)) }
        }
        return .failure(.unknownHost)
    }

    private struct Version: Decodable { var v: Int }

    private static func version(of json: Data) -> Int? {
        (try? JSONDecoder().decode(Version.self, from: json))?.v
    }
}

/// What a decrypted alert shows (#1129): the host's words, one thread per session, the category whose actions it takes
/// and the ids a tap routes by.
public struct PushNotice: Equatable, Sendable {
    public enum Level: Equatable, Sendable {
        case passive, active, timeSensitive
    }

    /// Categories shared with the connected notifications (#438): a tool approval (Allow / Deny), a question.
    public static let approvalCategory = "approval"
    public static let questionCategory = "question"
    /// userInfo keys: the same as a connected notification's (PercolatorUI `NotificationClick`, `NotificationAction`),
    /// so a tap or an action takes one path. `notification` = the host's notification id (a clear names it).
    public static let hostKey = "host"
    public static let sessionKey = "session"
    public static let agentKey = "agent"
    public static let requestKey = "request"
    public static let notificationKey = "notification"

    /// The phone's `RemoteHost.id` whose key opened it.
    public let host: String
    public let alert: PushAlert

    public init(host: String, alert: PushAlert) {
        self.host = host
        self.alert = alert
    }

    public var title: String { alert.title }
    public var subtitle: String? { alert.subtitle }
    public var body: String { alert.body }
    /// One thread per session (the decrypted id, not the relay's hint); test pushes (no session) share one.
    public var threadIdentifier: String { alert.sessionID?.description ?? Self.testThread }

    static let testThread = "test"

    public var categoryIdentifier: String? {
        guard alert.kind == .waiting else { return nil }
        return alert.approval == nil ? Self.questionCategory : Self.approvalCategory
    }

    /// As the host's relay hint: needs-you kinds break through Focus, a terminal's bell stays quiet.
    public var level: Level {
        switch alert.kind {
        case .waiting: .timeSensitive
        case .terminal: .passive
        default: .active
        }
    }

    public var userInfo: [String: String] {
        var info = [Self.hostKey: Self.hostValue(host), Self.notificationKey: alert.notificationID]
        // A test push has no session: a tap only opens the app.
        if let session = alert.sessionID { info[Self.sessionKey] = session.description }
        if let agent = alert.approval?.agent ?? alert.agentID { info[Self.agentKey] = agent.description }
        if let approval = alert.approval {
            info[Self.requestKey] = approval.request
        }
        return info
    }

    /// `HostRef.remote(id).rawValue`.
    static func hostValue(_ id: String) -> String { HostRef.remote(id).rawValue }
}
