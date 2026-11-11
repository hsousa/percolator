import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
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
    @ObservationIgnored private let lifecycle: HostsLifecycle?

    init(options: LaunchOptions = LaunchOptions()) {
        do {
            let flavor = try AppFlavor.current()
            let storage = try options.isUITesting
                ? Self.uiTestStorage()
                : HostStorage.appGroup(flavor.appGroup, keychainAccessGroup: flavor.keychainAccessGroup)
            // A placeholder: the person names this device when pairing (#433); no device-name entitlement.
            let hosts = HostsStore(registry: storage.makeRegistry(), identity: storage.makeIdentity(), deviceName: UIDevice.current.model)
            if let link = options.pairingLink {
                try hosts.addHost(link: PairingLink.parse(link))
            }
            let lifecycle = HostsLifecycle(hosts: hosts, paths: NetworkPathMonitor.paths())
            self.lifecycle = lifecycle
            phase = .ready(hosts, flavor)
            lifecycle.start()
        } catch {
            lifecycle = nil
            phase = .unavailable(String(describing: error))
        }
    }

    /// `-UITesting` (#431): a registry in a fresh temporary directory and in-memory secrets, so every launch starts
    /// unpaired and nothing reaches the App Group or keychain.
    static func uiTestStorage() throws -> HostStorage {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ui-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return HostStorage(registryFile: directory.appending(path: "hosts.json"), secrets: InMemorySecretStore())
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
        case .active: lifecycle.enterForeground()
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
