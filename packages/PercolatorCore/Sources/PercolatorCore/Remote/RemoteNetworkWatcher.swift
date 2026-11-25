import Foundation
import Network

/// Tells remote access the network changed (#967), once it settled: `onChange` runs after a `quiet` period with no
/// change (a Wi-Fi switch reports several updates in a row), at most one at a time; a change while it runs runs it again
/// after another quiet period. `Daemon` feeds it `pathChanges()` and points it at `RemoteListener.networksChanged`.
actor RemoteNetworkWatcher {
    private let changes: AsyncStream<Void>
    private let clock: any Clock<Duration>
    private let quiet: Duration
    private let onChange: @Sendable () async -> Void
    private var consumer: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    /// A change arrived since the running quiet period started.
    private var dirty = false
    private var stopped = false
    /// Changes received (for tests).
    private(set) var changesSeen = 0

    init(
        changes: AsyncStream<Void>, clock: any Clock<Duration> = ContinuousClock(), quiet: Duration = .seconds(2),
        onChange: @escaping @Sendable () async -> Void
    ) {
        self.changes = changes
        self.clock = clock
        self.quiet = quiet
        self.onChange = onChange
    }

    func start() {
        guard consumer == nil, !stopped else { return }
        let changes = changes
        consumer = Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                await self.changed()
            }
        }
    }

    /// Final: no `onChange` starts after it returns (one already running finishes first).
    func stop() async {
        stopped = true
        consumer?.cancel()
        timer?.cancel()
        await consumer?.value
        await timer?.value
        consumer = nil
        timer = nil
    }

    private func changed() {
        guard !stopped else { return }
        changesSeen += 1
        dirty = true
        guard timer == nil else { return }
        timer = Task { [weak self] in await self?.settle() }
    }

    /// Sleeps quiet periods until one passes without a change, then runs `onChange`; again while changes came in during it.
    private func settle() async {
        while dirty, !stopped {
            repeat {
                dirty = false
                do { try await clock.sleep(for: quiet) } catch { break }
            } while dirty && !stopped && !Task.isCancelled
            guard !stopped, !Task.isCancelled else { break }
            await onChange()
        }
        timer = nil
    }

    /// Every change of this Mac's network path (interfaces, addresses), from `NWPathMonitor`; the first one is the path at
    /// start. The monitor stops when the stream ends.
    static func pathChanges() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { _ in continuation.yield() }
        continuation.onTermination = { _ in monitor.cancel() }
        monitor.start(queue: DispatchQueue(label: "dev.percolator.daemon.remote-network"))
        return stream
    }
}
