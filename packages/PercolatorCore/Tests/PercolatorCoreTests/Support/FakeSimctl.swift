import Foundation
@testable import PercolatorCore

final class FakeSimctl: SimctlRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [Result<Data, Error>]
    private var recorded: [[String]] = []

    init(responses: [Data]) { queue = responses.map { .success($0) } }
    init(failures: [Error]) { queue = failures.map { .failure($0) } }
    init(script: [Result<Data, Error>]) { queue = script }

    var calls: [[String]] { lock.withLock { recorded } }

    func run(_ arguments: [String]) async throws -> Data {
        try lock.withLock {
            recorded.append(arguments)
            guard !queue.isEmpty else { return Data() }
            return try queue.removeFirst().get()
        }
    }
}
