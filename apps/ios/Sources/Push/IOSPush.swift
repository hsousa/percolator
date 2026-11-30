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
    @ObservationIgnored private let isUITesting: Bool
    @ObservationIgnored private var refresher: Task<Void, Never>?

    init(hosts: HostsStore, flavor: AppFlavor, secrets: any SecretStore, isUITesting: Bool) {
        self.isUITesting = isUITesting
        settings = PushSettingsStore(defaults: isUITesting ? nil : UserDefaults(suiteName: flavor.appGroup))
        let client = isUITesting ? Self.uiTestRelay(flavor) : PushRelayClient(origin: URL(string: flavor.pushRelay)!)
        registration = PushRelayRegistration(target: flavor.pushTarget, secrets: secrets, client: client)
        coordinator = PushCoordinator(hosts: hosts, settings: settings, registration: registration, keys: PushHostKeys(secrets: secrets))
    }

    func start() {
        coordinator.start()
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

/// Hands APNs' answers to the app's push model (`UIApplicationDelegateAdaptor`).
@MainActor
final class PushAppDelegate: NSObject, UIApplicationDelegate {
    var push: IOSPush?

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        push?.tokenReceived(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        push?.apnsFailed(error)
    }
}
