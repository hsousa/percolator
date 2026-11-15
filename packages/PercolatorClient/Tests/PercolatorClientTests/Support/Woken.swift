import Observation
import Synchronization

/// Whether what `read` reads was written since this was made: one-shot, set synchronously inside the write.
final class Woken: Sendable {
    private let flag = Mutex(false)
    var value: Bool { flag.withLock { $0 } }

    @MainActor init(_ read: @MainActor () -> Void) {
        withObservationTracking { read() } onChange: { [self] in flag.withLock { $0 = true } }
    }
}
