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
    /// Live video (browser, simulator tabs) for `VideoGrace.away` after the app leaves (#1196), fed from the scene phase.
    @ObservationIgnored let videoGrace = VideoGrace()
    /// Preview tabs' language and Wrap Lines (#1172, #1173), kept across launches; memory only under UI tests.
    @ObservationIgnored let previewTextOptions: PreviewTextOptions
    /// Background time held while the video grace runs.
    @ObservationIgnored private var videoAssertion: BackgroundAssertion?

    /// `launchedInBackground`: iOS woke the app with no scene (a notification action, a silent push, #1130): no host
    /// connects until the foreground; a background answer holds only its own host's link.
    init(options: LaunchOptions = LaunchOptions(), launchedInBackground: Bool = false) {
        scanLink = options.scanLink
        hidesDemoBar = options.hidesDemoBar
        isUITesting = options.isUITesting
        testAttachFile = options.attachFile
        previewTextOptions = PreviewTextOptions(defaults: options.isUITesting ? nil : .standard)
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
            // Links stay open in the background, each host told so (#1196).
            let lifecycle = HostsLifecycle(hosts: hosts, paths: NetworkPathMonitor.paths(), reportsPresence: true)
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

    /// A scene reports the host, session and agents' tabs it shows while it is in the foreground (nil otherwise, or once
    /// gone); every host's store gets the sessions and panel tabs shown on it (sent again by the store on each reconnect).
    func setShown(_ scene: UUID, _ session: HostSession?, agents: Set<AgentID> = [], panelTabs: Set<PanelTabID> = [], hosts: HostsStore) {
        shown.set(scene, session, agents: agents, panelTabs: panelTabs)
        for host in hosts.hosts { shown.report(to: host.store, on: host.ref) }
    }

    /// The app's aggregate scene phase: background keeps connected links (each host hears `background`) and parks the
    /// rest; active checks the kept links and starts the parked hosts (#1196). Video follows `videoGrace`.
    func scenePhaseChanged(to phase: ScenePhase) {
        switch phase {
        case .background: startVideoGrace()
        case .active: endVideoGrace()
        default: break
        }
        guard let lifecycle else { return }
        switch phase {
        case .background:
            // Background time so every host hears `background` (it pushes to the phone again) and the parked hosts'
            // links close cleanly before iOS suspends the app.
            let assertion = BackgroundAssertion(name: "Report background to hosts")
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

extension AppModel {
    /// The grace runs under background time (a suspended app's timer can't fire): it ends when iOS's time runs out, and
    /// the time is given back a moment after the video stopped (the tabs' detaches go out), or at once when the app is
    /// back.
    fileprivate func startVideoGrace() {
        let grace = videoGrace
        grace.setForeground(false)
        videoAssertion?.end()
        let assertion = BackgroundAssertion(name: "Video grace") { grace.endNow() }
        videoAssertion = assertion
        Task { [weak self] in
            for await live in Observations({ grace.live }) where !live { break }
            try? await Task.sleep(for: .seconds(1))
            assertion.end()
            if self?.videoAssertion === assertion { self?.videoAssertion = nil }
        }
    }

    fileprivate func endVideoGrace() {
        videoGrace.setForeground(true)
        videoAssertion?.end()
        videoAssertion = nil
    }
}

/// A `UIApplication` background task, ended once: by its owner or when iOS's time runs out.
@MainActor
private final class BackgroundAssertion {
    private var id = UIBackgroundTaskIdentifier.invalid

    /// `onExpire` runs when iOS's time runs out, before the task ends.
    init(name: String, onExpire: @escaping @MainActor () -> Void = {}) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                onExpire()
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
