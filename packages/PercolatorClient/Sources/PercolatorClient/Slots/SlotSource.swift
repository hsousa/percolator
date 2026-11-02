import PercolatorProtocol

/// What `SlotQueue` needs from a daemon connection. `DaemonClient` is the real one; tests script their own.
public protocol SlotSource: AnyObject, Sendable {
    func followSlots() async throws -> (snapshot: SlotSnapshot, events: AsyncStream<SlotSnapshot>)
    func unfollowSlots() async throws
    func prioritizeSlot(session: SessionID, minutes: Int?) async throws
    func cancelSlot(job: String) async throws
}

extension DaemonClient: SlotSource {}
