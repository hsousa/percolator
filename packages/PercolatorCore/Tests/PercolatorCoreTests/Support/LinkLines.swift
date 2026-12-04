import Synchronization
@testable import PercolatorCore

/// Collects the lines a `LinkTrace` would log.
final class LinkLines: Sendable {
    private let lines = Mutex<[String]>([])

    var sink: LinkTrace.Sink { { line in self.lines.withLock { $0.append(line) } } }
    var all: [String] { lines.withLock { $0 } }
    var last: String? { all.last }
}
