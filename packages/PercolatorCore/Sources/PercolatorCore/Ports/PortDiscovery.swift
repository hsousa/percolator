import Foundation
import os
import PercolatorProtocol

/// A session's dev server feed: `snapshot` now, then `events` each time its server list changes. Cancel by `unsubscribe(id)`
/// or by ending the stream's iteration.
struct PortSubscription: Sendable {
    let id: UUID
    let snapshot: PortsSnapshot
    let events: AsyncStream<PortsSnapshot>
}

protocol PortSubscribing: Sendable {
    func subscribe(_ session: SessionID) async -> PortSubscription
    func unsubscribe(_ id: UUID) async
}

/// Polls `lsof` for TCP listeners while anyone is subscribed and attributes them to sessions through their process roots.
/// The first subscriber starts polling with an immediate scan; the last one leaving stops it. A session's subscribers get a
/// snapshot only when its server list changes. A failed or timed-out `lsof` keeps the last lists and tries again next tick.
actor PortDiscovery: PortSubscribing {
    /// Process roots of EVERY session that has processes, not only subscribed ones: each scan attributes all listeners and
    /// caches every session's list, so a later subscriber to another session gets the last scan's list (at most one interval
    /// old) with no extra lsof run. A session absent from the result has no servers.
    typealias Roots = @Sendable () async -> [SessionID: [SessionRoot]]

    static let lsof = URL(filePath: "/usr/sbin/lsof")
    static let lsofArguments = ["-nP", "-w", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"]
    static let lsofTimeout: Duration = .seconds(5)

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "ports")

    private struct Subscriber {
        let session: SessionID
        let continuation: AsyncStream<PortsSnapshot>.Continuation
    }

    private let runner: any CommandRunning
    private let roots: Roots
    private let tree: @Sendable () -> ProcessTree
    private let interval: Duration
    private let clock: any Clock<Duration>

    private var subscribers: [UUID: Subscriber] = [:]
    /// Subscribes waiting on the first scan; polling doesn't stop under them.
    private var joining = 0
    /// Every session's servers from the last successful scan of this polling run.
    private var known: [SessionID: [DiscoveredServer]] = [:]
    private var firstScan: Task<Void, Never>?
    private var loop: Task<Void, Never>?
    /// Bumped when polling stops, so a scan still in flight from that run can't write into the next.
    private var generation = 0
    /// Test hook: awaited by `subscribe` after the first scan, while it still counts as joining.
    private var afterFirstScan: (@Sendable () async -> Void)?

    init(
        runner: any CommandRunning = ProcessRunner(),
        roots: @escaping Roots,
        tree: @escaping @Sendable () -> ProcessTree = { ProcessTree.live() },
        interval: Duration = .seconds(3),
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.runner = runner
        self.roots = roots
        self.tree = tree
        self.interval = interval
        self.clock = clock
    }

    func subscribe(_ session: SessionID) async -> PortSubscription {
        if loop == nil { start() }
        joining += 1
        await firstScan?.value
        await afterFirstScan?()
        joining -= 1
        // Same isolated stretch as reading `known`: later pushes compare against exactly what this snapshot holds.
        let id = UUID()
        let (events, continuation) = AsyncStream<PortsSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        subscribers[id] = Subscriber(session: session, continuation: continuation)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        assert(loop != nil, "`joining` keeps polling alive while a subscribe awaits the first scan")
        return PortSubscription(id: id, snapshot: PortsSnapshot(sessionID: session, servers: known[session] ?? []), events: events)
    }

    /// Subscribes waiting on the first scan (tests).
    var joiningCount: Int { joining }

    func setAfterFirstScan(_ hook: (@Sendable () async -> Void)?) { afterFirstScan = hook }

    func unsubscribe(_ id: UUID) {
        guard let subscriber = subscribers.removeValue(forKey: id) else { return }
        subscriber.continuation.finish()
        if subscribers.isEmpty, joining == 0 { stop() }
    }

    private func start() {
        let scan = Task { await self.scan() }
        firstScan = scan
        loop = Task {
            await scan.value
            while !Task.isCancelled {
                do { try await clock.sleep(for: interval) } catch { return }
                await self.scan()
            }
        }
    }

    private func stop() {
        loop?.cancel()
        firstScan?.cancel()
        loop = nil
        firstScan = nil
        known = [:]
        generation += 1
    }

    private func scan() async {
        let run = generation
        let roots = await roots()
        let output: String
        do {
            let result = try await runner.run(
                Self.lsof, arguments: Self.lsofArguments, currentDirectory: nil, environment: nil, timeout: Self.lsofTimeout
            )
            // lsof exits 1 with no output when nothing is listening.
            guard result.status == 0 || (result.status == 1 && result.stderr.isEmpty) else {
                Self.logger.error("lsof exited \(result.status): \(result.stderr, privacy: .public)")
                return
            }
            output = result.stdout
        } catch {
            if !(error is CancellationError) { Self.logger.error("lsof failed: \(String(describing: error), privacy: .public)") }
            return
        }
        guard run == generation, !Task.isCancelled else { return }
        let found = PortAttribution.attribute(listeners: ListenerParser.parse(output), tree: tree(), roots: roots)
        let previous = known
        known = found
        for subscriber in subscribers.values {
            let servers = found[subscriber.session] ?? []
            guard servers != previous[subscriber.session] ?? [] else { continue }
            subscriber.continuation.yield(PortsSnapshot(sessionID: subscriber.session, servers: servers))
        }
    }
}
