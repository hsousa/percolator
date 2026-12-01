import Foundation
import PercolatorProtocol

/// The store's `client.activity` state (`DaemonStore.activity`, #1127).
struct ActivitySync {
    var wanted: ClientActivityParams?
    /// A refresh (the same report again) waits to be sent.
    var refresh = false
    /// The last report sent, on which link (`linkGeneration`).
    var sent: (link: Int, params: ClientActivityParams)?
    /// The send in flight; each waits for the last, so the host hears reports in order.
    var tail: Task<Void, Never>?
}

/// The person's presence at this client, told to one host (#1127): sent after every connect and when it changes;
/// `refresh` sends the same report again (an active Mac's keepalive). Answers and failures are ignored: the next
/// change or connect sends again.
extension DaemonStore {
    public func setActivity(_ params: ClientActivityParams, refresh: Bool = false) {
        guard params != activity.wanted || refresh else { return }
        activity.wanted = params
        activity.refresh = activity.refresh || refresh
        syncActivity()
    }

    /// Queues one send behind the previous (newest report wins when its turn comes). Runs after each `adopt`.
    func syncActivity() {
        let previous = activity.tail
        activity.tail = Task { [weak self] in
            await previous?.value
            await self?.sendActivity()
        }
    }

    /// Test seam: returns once every queued send ran.
    func activitySettled() async {
        while let tail = activity.tail {
            await tail.value
            if activity.tail == tail { return }
        }
    }

    private func sendActivity() async {
        guard let link, let params = activity.wanted else { return }
        let generation = linkGeneration
        let refresh = activity.refresh
        if !refresh, let sent = activity.sent, sent.link == generation, sent.params == params { return }
        activity.refresh = false
        activity.sent = (generation, params)
        // A failure means the link went: the next one sends again (a new `linkGeneration`).
        _ = try? await link.request(.clientActivity(params))
    }
}
