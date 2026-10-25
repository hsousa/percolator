import PercolatorProtocol

/// How many live sessions run and how many wait on the person: all the menu bar label and the Dock badge need, so they
/// follow this value and not every session.
public struct AttentionCounts: Equatable, Sendable {
    public let running: Int
    public let waiting: Int

    public init(running: Int = 0, waiting: Int = 0) {
        self.running = running
        self.waiting = waiting
    }

    public init(sessions: some Sequence<Session>) {
        var running = 0
        var waiting = 0
        for session in sessions {
            switch session.status {
            case .running: running += 1
            case .waiting: waiting += 1
            default: break
            }
        }
        self.init(running: running, waiting: waiting)
    }
}
