import AppKit
import CoreGraphics
import PercolatorClient
import PercolatorProtocol

/// Tells every connected host whether the person is at this Mac (#1127): idle time from `CGEventSource`, the screen
/// lock from the `com.apple.screenIsLocked`/`Unlocked` distributed notifications, and the notification permission.
/// The rules (thresholds, what is a change) are PercolatorClient `ClientActivityReporter`'s; each store sends a report
/// once per change per link and again after every connect.
@MainActor final class MacActivityMonitor {
    private var reporter: ClientActivityReporter<ContinuousClock>?
    private var task: Task<Void, Never>?
    private var observers: [any NSObjectProtocol] = []
    private var locked = false
    /// The last report, for a host added later.
    private(set) var current: ClientActivityParams?

    /// Starts sampling; `stores` = every host's store now, `allowed` = the notification permission (nil = unknown).
    func start(stores: @escaping @MainActor () -> [DaemonStore], allowed: @escaping @MainActor () -> Bool?) {
        guard task == nil else { return }
        let reporter = ClientActivityReporter(
            clock: ContinuousClock(),
            sample: { [weak self] in
                ActivitySample(secondsSinceInput: Self.secondsSinceInput(), locked: self?.locked ?? false, notificationsAllowed: allowed())
            },
            report: { [weak self] params, refresh in
                self?.current = params
                for store in stores() { store.setActivity(params, refresh: refresh) }
            })
        self.reporter = reporter
        let center = DistributedNotificationCenter.default()
        for (name, isLocked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            observers.append(center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.locked = isLocked
                    self?.reporter?.evaluate()
                }
            })
        }
        task = Task { await reporter.run() }
    }

    /// Re-samples now (the permission may have changed).
    func evaluate() { reporter?.evaluate() }

    /// A store that joined after the last report gets it now.
    func adopt(_ store: DaemonStore) {
        if let current { store.setActivity(current) }
    }

    func stop() {
        task?.cancel()
        task = nil
        for observer in observers { DistributedNotificationCenter.default().removeObserver(observer) }
        observers = []
    }

    /// Seconds since the last keyboard, mouse or trackpad input in this login session.
    private static func secondsSinceInput() -> Double {
        // `kCGAnyInputEventType` (~0): any kind of input.
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }
}
