import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import UIKit
import UserNotifications

/// The app's push glue (ADR 0033, #1128): APNs token -> relay registration (Client `PushRelayRegistration`), settings
/// (App Group defaults) and every host's `push.register` (Client `PushCoordinator`), plus the system permission that
/// Settings ▸ Notifications and the sessions-list banner show. Rules live in Client/PercolatorUI; this only talks to iOS.
@MainActor @Observable
final class IOSPush {
    let settings: PushSettingsStore
    let registration: PushRelayRegistration
    /// The system's notification permission; nil until first read (or under `-UITesting`: not determined).
    private(set) var permission: NotificationPermission?
    @ObservationIgnored private let coordinator: PushCoordinator
    /// Each host's needs-you count (App Group, shared with the notification extension) and the badge (#1129).
    @ObservationIgnored private let badgeCounts: PushBadgeCounts
    @ObservationIgnored private let badgeSync: PushBadgeSync
    @ObservationIgnored private let hosts: HostsStore
    @ObservationIgnored private let secrets: any SecretStore
    @ObservationIgnored private let isUITesting: Bool
    @ObservationIgnored private var refresher: Task<Void, Never>?

    init(hosts: HostsStore, flavor: AppFlavor, secrets: any SecretStore, isUITesting: Bool) {
        self.isUITesting = isUITesting
        let defaults = isUITesting ? nil : UserDefaults(suiteName: flavor.appGroup)
        settings = PushSettingsStore(defaults: defaults)
        self.hosts = hosts
        self.secrets = secrets
        badgeCounts = PushBadgeCounts(defaults: defaults)
        badgeSync = PushBadgeSync(hosts: hosts, counts: badgeCounts) { count in
            // Under -UITesting the simulator's badge is left alone.
            guard !isUITesting else { return }
            UNUserNotificationCenter.current().setBadgeCount(count)
        }
        let client = isUITesting ? Self.uiTestRelay(flavor) : PushRelayClient(origin: URL(string: flavor.pushRelay)!)
        registration = PushRelayRegistration(target: flavor.pushTarget, secrets: secrets, client: client)
        coordinator = PushCoordinator(hosts: hosts, settings: settings, registration: registration, keys: PushHostKeys(secrets: secrets))
    }

    func start() {
        coordinator.start()
        badgeSync.start()
        let registration = registration
        refresher = Task { await registration.run() }
        Task { await refreshPermission() }
        if isUITesting {
            // No APNs or relay in UI tests: a stand-in token, answered by the stand-in relay.
            Task { await registration.tokenReceived(Data(repeating: 0xAB, count: 32)) }
        }
    }

    // MARK: APNs

    func tokenReceived(_ token: Data) {
        Task { await registration.tokenReceived(token) }
    }

    func apnsFailed(_ error: any Error) {
        registration.apnsFailed(error.localizedDescription)
    }

    /// Asks iOS for a token (every launch while push is on and allowed; it answers through the app delegate).
    private func registerWithAPNs() {
        guard !isUITesting, settings.value.enabled, permission != .denied else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    // MARK: Clear

    /// A silent `/clear` push (#1129) while the app runs: as `clear(_:inbox:counts:)`, then the badge (a connected host's
    /// live count wins over the clear's).
    func clear(_ userInfo: [AnyHashable: Any]) async -> Bool {
        let inbox = PushInbox.load(hostIDs: hosts.remotes.compactMap(\.remote?.id), secrets: secrets, settings: settings.value)
        guard await Self.clear(userInfo, inbox: inbox, counts: badgeCounts) else { return false }
        badgeSync.apply()
        return true
    }

    /// Removes the delivered notifications the clear names and records that host's count. False when it isn't one this
    /// phone can open.
    private static func clear(_ userInfo: [AnyHashable: Any], inbox: PushInbox, counts: PushBadgeCounts) async -> Bool {
        guard let opened = inbox.clear(payload: PushInbox.payload(in: userInfo)),
              let key = inbox.hosts.first(where: { $0.id == opened.host })?.key else { return false }
        let (host, clear) = opened
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications().map {
            PushInbox.Delivered(identifier: $0.request.identifier, userInfo: $0.request.content.userInfo)
        }
        center.removeDeliveredNotifications(withIdentifiers: PushInbox.identifiers(clearing: clear, host: host, key: key, delivered: delivered))
        counts.record(clear.needsYouCount, host: host, sentAt: clear.sentAt)
        return true
    }

    // MARK: Permission

    /// Re-reads the system's state (launch, every return to the foreground) and registers with APNs when allowed.
    func refreshPermission() async {
        permission = isUITesting ? .notDetermined : await NotificationPermissionSection.read()
        registerWithAPNs()
    }

    /// The moments to ask (#1128): the first host paired, or the person turning push on. Asks only while undecided.
    func askIfUndecided() async {
        guard !isUITesting, settings.value.enabled, permission == .notDetermined else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await refreshPermission()
    }

    func setEnabled(_ on: Bool) {
        settings.value.enabled = on
        if on { Task { await askIfUndecided() } }
        registerWithAPNs()
    }

    // MARK: Problems

    /// The device-level push problem to show, if any (APNs first: without a token the relay can't be asked).
    var deviceProblem: PushStatusPresentation.State? {
        guard settings.value.enabled else { return nil }
        if let apns = registration.apnsFailure { return .apnsFailed(apns) }
        if let relay = registration.relayFailure { return .relayFailed(relay) }
        return nil
    }

    func banner(hosts: HostsStore) -> PushBannerPresentation? {
        PushBannerPresentation(
            enabled: settings.value.enabled, permission: permission, apnsFailure: registration.apnsFailure,
            relayFailure: registration.relayFailure, hostStates: hosts.remotes.map(\.store.pushState))
    }

    func perform(_ action: PushStatusPresentation.Action, host: HostConnection? = nil, hosts: HostsStore) {
        switch action {
        case .retryAPNs: registerWithAPNs()
        case .retryRelay: Task { await registration.registerIfNeeded() }
        case .retryHost: if let host { Task { await hosts.reconnect(host.ref) } }
        case .none: break
        }
    }

    /// `-UITesting`: a relay that answers every register with one fixed device id, never the network.
    private static func uiTestRelay(_ flavor: AppFlavor) -> PushRelayClient {
        PushRelayClient(origin: URL(string: flavor.pushRelay)!) { request in
            let body = try JSONEncoder().encode(PushRelayRegistered(id: "ui-test-device", secret: "ui-test-secret"))
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
}

/// The app's delegate (`UIApplicationDelegateAdaptor`): owns `AppModel`, made in `didFinishLaunching` whether or not a
/// scene follows (#1130: a notification action or silent push that launched the app needs the notification centre's
/// delegate and the hosts before it is delivered; with no scene the hosts stay parked), and hands APNs' answers to its
/// push model.
@MainActor
final class PushAppDelegate: NSObject, UIApplicationDelegate {
    private(set) lazy var model = AppModel(launchedInBackground: UIApplication.shared.applicationState == .background)
    var push: IOSPush? { model.push }

    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        _ = model
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        push?.tokenReceived(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        push?.apnsFailed(error)
    }

    /// The relay's silent `/clear` (#1129).
    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        // Made at launch even without a scene (nil only while storage is unavailable).
        guard let push, await push.clear(userInfo) else { return .noData }
        return .newData
    }
}
