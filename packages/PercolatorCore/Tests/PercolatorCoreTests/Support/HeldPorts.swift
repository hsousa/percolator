import Foundation
import PercolatorProtocol
@testable import PercolatorCore

/// A `PortSubscribing` the test drives, like `HeldFiles`: while held, subscribes wait (counted as entered) until
/// `release()`; each subscription's snapshot is `initial[session]` (else empty); `push` yields to that session's live
/// streams; records every `unsubscribe(id)` and counts streams ended.
actor HeldPorts: PortSubscribing {
    private var held = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var callWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0
    private(set) var ended = 0
    private(set) var handedOut: [UUID] = []
    private(set) var unsubscribed: [UUID] = []
    private var feeds: [UUID: (session: SessionID, continuation: AsyncStream<PortsSnapshot>.Continuation)] = [:]
    private var initial: [SessionID: [DiscoveredServer]] = [:]

    static func server(port: Int, pid: Int32 = 100) -> DiscoveredServer {
        DiscoveredServer(
            port: port, url: "http://localhost:\(port)", processName: "node", pid: pid,
            source: .terminal(TerminalID(host: HostID(rawValue: "t"), local: "term"))
        )
    }

    func setInitial(_ servers: [DiscoveredServer], for session: SessionID) { initial[session] = servers }

    func hold() { held = true }

    func release() {
        held = false
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters = []
    }

    /// Wakes the parked `waitFor…` calls so each re-checks (or sees its cancellation): a cancelled test returns instead
    /// of waiting forever (#496). Never opens a hold.
    private func wakeCallWaiters() {
        callWaiters.forEach { $0.resume() }
        callWaiters = []
    }

    func waitForCalls(_ count: Int) async {
        while calls < count, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { callWaiters.append($0) }
            } onCancel: {
                Task { await self.wakeCallWaiters() }
            }
        }
    }

    /// Whether every subscription handed out was given back by `unsubscribe(id)`.
    var allReleased: Bool { !handedOut.isEmpty && Set(handedOut).isSubset(of: Set(unsubscribed)) }

    func push(_ snapshot: PortsSnapshot) {
        for feed in feeds.values where feed.session == snapshot.sessionID { feed.continuation.yield(snapshot) }
    }

    /// Ends `session`'s live streams from the service side, as if it stopped by itself (no `unsubscribe` recorded).
    func finishStreams(of session: SessionID) {
        for feed in feeds.values where feed.session == session { feed.continuation.finish() }
    }

    func subscribe(_ session: SessionID) async -> PortSubscription {
        calls += 1
        callWaiters.forEach { $0.resume() }
        callWaiters = []
        if held { await withCheckedContinuation { releaseWaiters.append($0) } }
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: PortsSnapshot.self, bufferingPolicy: .bufferingNewest(16))
        continuation.onTermination = { [weak self] _ in Task { await self?.streamEnded() } }
        feeds[id] = (session, continuation)
        handedOut.append(id)
        return PortSubscription(id: id, snapshot: PortsSnapshot(sessionID: session, servers: initial[session] ?? []), events: stream)
    }

    func unsubscribe(_ id: UUID) {
        unsubscribed.append(id)
        feeds.removeValue(forKey: id)?.continuation.finish()
    }

    private func streamEnded() { ended += 1 }
}
