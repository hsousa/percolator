import Foundation
import Synchronization

/// The provider calls a test saw, in order.
final class ProviderCallLog: Sendable {
    private let calls = Mutex<[String]>([])

    func add(_ call: String) { calls.withLock { $0.append(call) } }
    var all: [String] { calls.withLock { $0 } }
    func contains(_ call: String) -> Bool { all.contains(call) }
    func reset() { calls.withLock { $0.removeAll() } }
}
