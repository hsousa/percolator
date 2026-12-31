import Foundation
import PercolatorProtocol
import Synchronization

/// One hub event as connections send it (#630): every connection's forwarding loop gets this same object, and each form
/// of its frame is encoded once, by whichever connection asks first. A per-connection form (a device's own `devices`
/// list, a withheld invitation) is never cached here.
public final class SharedEvent: Sendable {
    enum Form: Hashable, Sendable {
        /// As published: local, verified, non-tool connections.
        case full
        /// Without `contextID` (`DaemonServer.withoutBrowserContext`): remote, tool and unverified local connections.
        case withoutBrowserContext
    }

    public let sequenced: SequencedEvent
    private let frames = Mutex<[Form: Frame]>([:])
    private let encodes = Atomic<Int>(0)

    /// The connection it is for; nil = every one.
    let only: UUID?

    init(_ sequenced: SequencedEvent, only: UUID? = nil) {
        self.sequenced = sequenced
        self.only = only
    }

    /// Encodes done so far (tests).
    var encodeCount: Int { encodes.load(ordering: .relaxed) }

    /// The frame in `form`, encoded under the lock so concurrent connections never encode it twice.
    func frame(_ form: Form) throws -> Frame {
        try frames.withLock { frames in
            if let frame = frames[form] { return frame }
            let event = form == .full ? sequenced : SequencedEvent(
                seq: sequenced.seq, event: DaemonServer.withoutBrowserContext(sequenced.event))
            let frame = try Envelope.event(event).frame()
            encodes.add(1, ordering: .relaxed)
            frames[form] = frame
            return frame
        }
    }
}
