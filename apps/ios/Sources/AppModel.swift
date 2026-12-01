import Foundation
import Observation
import PercolatorClient
import PercolatorDemo
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// The app's composition root: the flavor, the App Group host store (no local daemon) and its mobile lifecycle.
@MainActor @Observable
final class AppModel {
    enum Phase {
        case ready(HostsStore, AppFlavor)
        /// The flavor or the App Group can't be read: nothing may start (a fallback location would mint a second device
        /// identity and registry).
        case unavailable(String)
    }

    let phase: Phase
    /// The stand-in scanner's link (`-PercolatorScanLink`, Debug).
    let scanLink: String?
    /// `-PercolatorDemoScreenshot` (Debug): the demo bar is hidden.
    let hidesDemoBar: Bool
    /// `-UITesting` (Debug): test-only controls show (the size-class switch).
    let isUITesting: Bool
    /// `-PercolatorUITestAttachFile` (Debug): what the composer's Files attaches without the picker.
    let testAttachFile: URL?
    /// The name this device pairs under, chosen on the pairing sheet (#433).
    @ObservationIgnored let deviceNames: DeviceNameDefaults
    @ObservationIgnored private let lifecycle: HostsLifecycle?
    @ObservationIgnored private var activation: (any NSObjectProtocol)?
    /// Push (#1128): relay registration, settings, every host's `push.register`; nil while unavailable.
    @ObservationIgnored private(set) var push: IOSPush?
    /// Each host's registries (#982), nil while unavailable.
    @ObservationIgnored private(set) var scopes: HostScopes?
    /// Connected notifications (#438): centre, person approvals, responses; nil while unavailable.
    @ObservationIgnored private(set) var notifications: IOSNotifications?
    /// What a tapped notification asks a scene to show, until its host has the session (#438).
    let routes = PendingRoutes()
    /// What each foreground scene shows (#728): each host's store reports its share as `session.visible`.
    @ObservationIgnored private let shown = ViewingWindows()

    /// `launchedInBackground`: iOS woke the app with no scene (a notification action, a silent push, #1130): no host
    /// connects until the foreground; a background answer holds only its own host's link.
    init(options: LaunchOptions = LaunchOptions(), launchedInBackground: Bool = false) {
        scanLink = options.scanLink
        hidesDemoBar = options.hidesDemoBar
        isUITesting = options.isUITesting
        testAttachFile = options.attachFile
        // Attachment copies of earlier launches (picked and pasted files, Quick Look's).
        ImportedFiles.removeStale()
        AttachmentPreviewFiles.removeStale()
        var names = DeviceNameDefaults(defaults: nil)
        do {
            let flavor = try AppFlavor.current()
            let storage = try options.isUITesting
                ? Self.uiTestStorage()
                : HostStorage.appGroup(flavor.appGroup, keychainAccessGroup: flavor.keychainAccessGroup)
            if !options.isUITesting { names = DeviceNameDefaults(defaults: UserDefaults(suiteName: flavor.appGroup)) }
            // The device model until the person names this device (no device-name entitlement).
            let deviceName = names.name(fallback: UIDevice.current.model)
            let hosts = HostsStore(registry: storage.makeRegistry(), identity: storage.makeIdentity(), deviceName: deviceName)
            if let link = options.pairingLink {
                try hosts.addHost(link: PairingLink.parse(link))
            }
            if options.startsDemo { Self.startDemo(on: hosts) }
            let lifecycle = HostsLifecycle(hosts: hosts, paths: NetworkPathMonitor.paths())
            self.lifecycle = lifecycle
            deviceNames = names
            phase = .ready(hosts, flavor)
            let push = IOSPush(hosts: hosts, flavor: flavor, secrets: storage.secrets, isUITesting: options.isUITesting)
            self.push = push
            // While the app is open, each host notifies what the push settings choose for it (#438).
            let settings = push.settings
            let scopes = HostScopes(
                hosts: hosts, isUITesting: options.isUITesting, viewing: shown,
                kinds: { settings.value.connectedKinds(host: $0.remote?.id ?? "") })
            self.scopes = scopes
            scopes.start()
            let notifications = IOSNotifications(
                hosts: hosts, scopes: scopes, lifecycle: lifecycle, settings: settings, routes: routes,
                isUITesting: options.isUITesting)
            self.notifications = notifications
            notifications.start()
            push.start()
            lifecycle.start(inBackground: launchedInBackground)
            // A background launch's hosts start once the app is active, whatever the scene phase reported first.
            activation = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { lifecycle.enterForeground() } }
        } catch {
            lifecycle = nil
            deviceNames = names
            phase = .unavailable(String(describing: error))
        }
    }

    /// The demo (#485): a made-up host answered by a stand-in daemon in this process. Nothing is stored; a real pairing
    /// replaces it (`HostsStore.addHost`), and a relaunch starts unpaired.
    static func startDemo(on hosts: HostsStore) {
        hosts.startDemo(connector: DemoConnector(), name: String(localized: "Demo"))
    }

    /// A pairing sheet's model for `hosts` (#433).
    func makePairing(hosts: HostsStore, flavor: AppFlavor) -> PairingSheetModel {
        let names = deviceNames
        return PairingSheetModel(
            hosts: hosts, scheme: flavor.urlScheme, device: UIDevice.current.localizedModel, saveDeviceName: { names.save($0) }
        )
    }

    /// `-UITesting` (#431): a registry in a fresh temporary directory and in-memory secrets, so every launch starts
    /// unpaired and nothing reaches the App Group or keychain.
    static func uiTestStorage() throws -> HostStorage {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ui-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return HostStorage(registryFile: directory.appending(path: "hosts.json"), secrets: InMemorySecretStore())
    }

    /// A scene reports the host and session it shows while it is in the foreground (nil otherwise, or once gone); every
    /// host's store gets the sessions shown on it (sent again by the store on each reconnect).
    func setShown(_ scene: UUID, _ session: HostSession?, hosts: HostsStore) {
        shown.set(scene, session)
        for host in hosts.hosts { host.store.setVisibleSessions(shown.sessions(on: host.ref)) }
    }

    /// The app's aggregate scene phase: background closes every link, active starts them again.
    func scenePhaseChanged(to phase: ScenePhase) {
        guard let lifecycle else { return }
        switch phase {
        case .background:
            // Background time so the links close cleanly before iOS suspends the app (else the daemon sees half-open
            // sockets until they time out).
            let assertion = BackgroundAssertion(name: "Close host links")
            let closing = lifecycle.sceneEnteredBackground()
            Task {
                await closing.value
                assertion.end()
            }
        case .active:
            lifecycle.enterForeground()
            // The person may have changed notifications in Settings meanwhile; a due relay refresh goes too.
            if let push {
                Task {
                    await push.refreshPermission()
                    await push.registration.registerIfNeeded()
                }
            }
        default: break
        }
    }
}

/// A `UIApplication` background task, ended once: by its owner or when iOS's time runs out.
@MainActor
private final class BackgroundAssertion {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
