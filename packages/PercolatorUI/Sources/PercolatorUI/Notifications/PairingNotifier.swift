import PercolatorProtocol

/// Posts a notification when a device asks to pair with this Mac and the person can't see its prompt (the app is in
/// the background, or no window can show it: `PairingPromptState.needsNotification`), once per pairing, and removes
/// it once that pairing is resolved (approved, denied or expired, here or elsewhere) or replaced. A `quiet` pairing (the
/// daemon's hourly allowance is spent, #524) is never notified: its prompt still shows in a window.
@MainActor
public final class PairingNotifier {
    private var center: any NotificationPosting
    /// Every pairing posted: each is news once, even if a stale status brings it back.
    private var posted: Set<String> = []
    /// The pairing whose notification is delivered.
    private var delivered: String?

    public init(center: any NotificationPosting = NullNotificationCenter()) {
        self.center = center
    }

    /// Swaps in the real centre once the app can handle its clicks.
    public func useCenter(_ center: any NotificationPosting) { self.center = center }

    /// The local store's pending pairing changed, or whether its prompt can be seen did (`notify`: it can't).
    public func update(_ pending: PairingInfo?, notify: Bool) async {
        if let delivered, delivered != pending?.id {
            self.delivered = nil
            await center.removePairing(id: delivered)
        }
        guard let pending, notify, pending.quiet != true, posted.insert(pending.id).inserted else { return }
        delivered = pending.id
        await center.postPairing(PairingNotificationContent.make(from: pending))
    }
}
