import Foundation
import PercolatorProtocol

/// A long build/test job of a session finished.
public struct SlotFinishedNotice: Equatable, Sendable {
    public var sessionID: SessionID
    public var label: String
    /// Enqueue to admission.
    public var waited: TimeInterval
    /// Admission to now.
    public var ran: TimeInterval

    public init(sessionID: SessionID, label: String, waited: TimeInterval, ran: TimeInterval) {
        self.sessionID = sessionID
        self.label = label
        self.waited = waited
        self.ran = ran
    }
}

/// The ONE rule for which jobs left the queue between two snapshots (#746; notices and the footer's linger). Pure.
public enum SlotFinishes {
    /// Jobs of `previous` missing from `current`, in `previous`' order: `ran` were running (finished or stopped);
    /// `left` were waiting (cancelled, or, rarely, admitted and finished between two pushes: only its timeline tells).
    public static func vanished(previous: [SlotJob], current: [SlotJob]) -> (ran: [SlotJob], left: [SlotJob]) {
        let remaining = Set(current.map(\.id))
        let gone = previous.filter { !remaining.contains($0.id) }
        return (gone.filter { $0.state == .running }, gone.filter { $0.state != .running })
    }
}

/// Which queue changes become "long job finished" notices. Pure, like `NotificationPolicy`.
public enum SlotNotificationPolicy {
    /// A job running in `previous` and gone from `current`, mapped to a session, enqueued at least `threshold` seconds ago
    /// (wait included), whose session is not in `viewing`. nil `previous` is the baseline: nothing. A job that was waiting
    /// and vanished was cancelled, not finished. Callers reset their baseline to nil when the queue stops being live
    /// (`SlotQueue.isLive` goes false): an emptied queue after a disconnect is not "everything finished".
    public static func finished(
        previous: SlotSnapshot?, current: SlotSnapshot, viewing: Set<SessionID>, now: Date, threshold: TimeInterval = 600
    ) -> [SlotFinishedNotice] {
        guard let previous else { return [] }
        return SlotFinishes.vanished(previous: previous.jobs, current: current.jobs).ran.compactMap { job in
            guard let session = job.sessionID, !viewing.contains(session),
                  now.timeIntervalSince(job.enqueuedAt) >= threshold else { return nil }
            let admitted = job.admittedAt ?? job.enqueuedAt
            return SlotFinishedNotice(
                sessionID: session, label: job.lane,
                waited: max(0, admitted.timeIntervalSince(job.enqueuedAt)), ran: max(0, now.timeIntervalSince(admitted))
            )
        }
    }
}
