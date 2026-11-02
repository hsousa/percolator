import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// A `SessionTopics` that records each call in order, with what `probe` (say, a source's subscribe count) read at that
/// moment. `holdNextFollow` keeps the next `followSession` suspended (after it is recorded) until the hold is released.
@MainActor
final class FakeTopics: SessionTopics {
    enum Call: Equatable {
        case follow(SessionID), rejoin(SessionID), unfollow(SessionID)
    }

    private(set) var calls: [Call] = []
    /// `probe()` at each call, in the same order as `calls`.
    private(set) var probed: [Int] = []
    var probe: @MainActor () -> Int = { 0 }
    private var followHold: Hold?

    func holdNextFollow(_ hold: Hold) { followHold = hold }

    func followSession(_ session: SessionID) async {
        record(.follow(session))
        let hold = followHold
        followHold = nil
        await hold?.arrive()
    }

    func unfollowSession(_ session: SessionID) async { record(.unfollow(session)) }

    func rejoinSession(_ session: SessionID) async { record(.rejoin(session)) }

    private func record(_ call: Call) {
        calls.append(call)
        probed.append(probe())
    }
}
