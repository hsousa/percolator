import Foundation
import Synchronization
@testable import PercolatorClient

/// Records what the connector reports and lets a test wait for a given status.
final class StatusLog: Sendable {
    private let log = Mutex<[RemoteHostStatus]>([])
    let stream: AsyncStream<RemoteHostStatus>
    private let continuation: AsyncStream<RemoteHostStatus>.Continuation

    init() { (stream, continuation) = AsyncStream.makeStream(of: RemoteHostStatus.self) }

    var all: [RemoteHostStatus] { log.withLock { $0 } }
    var callback: @Sendable (RemoteHostStatus) -> Void {
        { [self] status in
            log.withLock { $0.append(status) }
            continuation.yield(status)
        }
    }

    func waitFor(_ match: (RemoteHostStatus) -> Bool) async {
        for await status in stream where match(status) { return }
    }
}

/// A pin store the test controls: `reads` are returned in order (the last one repeats).
final class PinBox: Sendable {
    private struct State {
        var reads: [String?]
        var written: [String] = []
        var failure: (any Error)?
    }
    private let state: Mutex<State>

    init(_ reads: [String?] = [nil], failure: (any Error)? = nil) {
        state = Mutex(State(reads: reads, failure: failure))
    }

    var written: [String] { state.withLock { $0.written } }

    func read() -> String? {
        state.withLock { state in
            if let written = state.written.last { return written }
            return state.reads.count > 1 ? state.reads.removeFirst() : state.reads.first ?? nil
        }
    }

    func write(_ key: String) throws {
        try state.withLock { state in
            if let failure = state.failure { throw failure }
            state.written.append(key)
        }
    }
}

/// The URLs a connector reported as working, in order.
final class AdvertisedLog: Sendable {
    struct Call: Equatable { let urls: [URL]; let carrying: URL }
    private let log = Mutex<[Call]>([])
    var all: [Call] { log.withLock { $0 } }
    var callback: @Sendable ([URL], URL) async -> Void { { [self] urls, carrying in log.withLock { $0.append(Call(urls: urls, carrying: carrying)) } } }
}

final class RouteLog: Sendable {
    private let log = Mutex<[URL]>([])
    var all: [URL] { log.withLock { $0 } }
    var callback: @Sendable (URL) async -> Void { { [self] url in log.withLock { $0.append(url) } } }
}
