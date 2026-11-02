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
        let remaining = Set(current.jobs.map(\.id))
        return previous.jobs.compactMap { job in
            guard job.state == .running, !remaining.contains(job.id),
                  let session = job.sessionID, !viewing.contains(session),
                  now.timeIntervalSince(job.enqueuedAt) >= threshold else { return nil }
            let admitted = job.admittedAt ?? job.enqueuedAt
            return SlotFinishedNotice(
                sessionID: session, label: job.label.isEmpty ? job.command : job.label,
                waited: max(0, admitted.timeIntervalSince(job.enqueuedAt)), ran: max(0, now.timeIntervalSince(admitted))
            )
        }
    }
}
