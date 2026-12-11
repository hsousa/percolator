import Foundation
import PercolatorProtocol

/// The ONE rule for which jobs left the queue between two snapshots (#746; the footer's linger). Pure.
public enum SlotFinishes {
    /// Jobs of `previous` missing from `current`, in `previous`' order: `ran` were running (finished or stopped);
    /// `left` were waiting (cancelled, or, rarely, admitted and finished between two pushes: only its timeline tells).
    public static func vanished(previous: [SlotJob], current: [SlotJob]) -> (ran: [SlotJob], left: [SlotJob]) {
        let remaining = Set(current.map(\.id))
        let gone = previous.filter { !remaining.contains($0.id) }
        return (gone.filter { $0.state == .running }, gone.filter { $0.state != .running })
    }
}
