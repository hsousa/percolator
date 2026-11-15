import Foundation
import PercolatorProtocol

/// Sessions by creation time (ties by id), kept sorted by binary-search moves so `DaemonStore` reads never sort (#627).
/// Its owner keeps it holding exactly the mirror's sessions; `move(from:to:)` reports when it finds otherwise.
struct SessionOrder {
    private(set) var sessions: [Session] = []

    init() {}

    /// One sort, for a whole replacement (a Welcome): cheaper than a move per session.
    init(sorting sessions: some Sequence<Session>) {
        self.sessions = sessions.sorted(by: Self.precedes)
    }

    private static func precedes(_ lhs: Session, _ rhs: Session) -> Bool {
        lhs.createdAt == rhs.createdAt ? lhs.id.description < rhs.id.description : lhs.createdAt < rhs.createdAt
    }

    /// Where `session` sits (or would): the first index not ordered before it.
    private func slot(of session: Session) -> Int {
        var low = 0, high = sessions.count
        while low < high {
            let mid = (low + high) / 2
            if Self.precedes(sessions[mid], session) { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Replaces `old` (nil: absent) with `new` (nil: removed). False, changing nothing, when `old` isn't at its slot:
    /// the order is out of step with its owner, who rebuilds it.
    mutating func move(from old: Session?, to new: Session?) -> Bool {
        if let old {
            let index = slot(of: old)
            guard sessions.indices.contains(index), sessions[index].id == old.id else { return false }
            if let new, new.createdAt == old.createdAt {
                sessions[index] = new
                return true
            }
            sessions.remove(at: index)
        }
        if let new { sessions.insert(new, at: slot(of: new)) }
        return true
    }
}
