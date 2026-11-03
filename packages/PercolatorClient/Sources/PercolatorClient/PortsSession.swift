import Foundation
import Observation
import PercolatorProtocol

/// One session's dev servers as a view model: follows the daemon's `ports` stream, resubscribes after a lost
/// connection. Share one per session (`PortsSessionRegistry`): a connection holds one ports subscription per session.
@MainActor @Observable
public final class PortsSession {
    public enum Phase: Equatable, Sendable {
        /// Following, no snapshot yet.
        case loading
        /// Following; `servers` is the daemon's latest list.
        case live
        /// Connection lost; `servers` is the last list seen until the next snapshot.
        case reconnecting
        /// The daemon has no port discovery (subscribe refused `invalidRequest`/`notFound`): no retrying. Archived or
        /// unknown sessions are not refused: the daemon answers them with an empty snapshot.
        case unavailable(String)
    }

    public let sessionID: SessionID
    public private(set) var servers: [DiscoveredServer] = []
    public private(set) var phase: Phase = .loading

    @ObservationIgnored private let provider: @MainActor () -> (any PortsSource)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The session's topic, held from the first subscribe until `stop` (#226).
    @ObservationIgnored private let hold: TopicHold

    public init(
        session: SessionID,
        source: @escaping @MainActor () -> (any PortsSource)?,
        backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        topic: SessionTopic? = nil
    ) {
        sessionID = session
        provider = source
        self.backoff = backoff
        self.sleep = sleep
        hold = TopicHold(topic)
    }

    public func start(after previous: Task<Void, Never>? = nil) {
        guard task == nil else { return }
        task = Task {
            await previous?.value
            await run()
        }
    }

    /// Stops following and unsubscribes, so the daemon stops scanning when nobody else follows; then leaves the topic.
    public func stop() async {
        let running = task
        running?.cancel()
        await running?.value
        task = nil
        servers = []
        guard running != nil else { return }
        if let source = provider() { try? await source.unsubscribe(ports: sessionID) }
        await hold.leave()
    }

    /// Accepted streams in a row that may end with no snapshot and still reset the backoff.
    static let maxQuietResubscribes = 3

    private func run() async {
        var attempt = 0
        var quietEnds = 0
        while !Task.isCancelled {
            // Remote daemons admit the stream only once the session's topic is joined (#226).
            await hold.join()
            if Task.isCancelled { return }
            if let source = provider() {
                do {
                    let snapshots = try await source.follow(ports: sessionID)
                    if quietEnds < Self.maxQuietResubscribes { attempt = 0 }
                    var delivered = false
                    for await snapshot in snapshots where snapshot.sessionID == sessionID {
                        if !delivered {
                            delivered = true
                            quietEnds = 0
                            attempt = 0
                        }
                        servers = snapshot.servers
                        phase = .live
                    }
                    if !delivered { quietEnds += 1 }
                } catch is CancellationError {
                    return
                } catch let error as ProtocolError where error.code == .notSubscribed {
                    // The connection lost (or never got) the topic: join again, then retry after the backoff.
                    await hold.rejoin()
                } catch let error as ProtocolError where [.notFound, .invalidRequest].contains(error.code) {
                    servers = []
                    phase = .unavailable(error.message)
                    return
                } catch {
                    // Fall through to the backoff below.
                }
            }
            if Task.isCancelled { return }
            phase = .reconnecting
            attempt += 1
            do { try await sleep(backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }
}
