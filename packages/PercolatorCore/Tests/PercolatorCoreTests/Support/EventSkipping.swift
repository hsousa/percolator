import PercolatorProtocol

extension AsyncStream<SequencedEvent>.Iterator {
    /// The next event that is not a `sidebar` layout event (those follow project and session changes, #304).
    mutating func nextSkippingSidebar() async -> SequencedEvent? {
        while let event = await next() {
            if case .sidebar = event.event { continue }
            return event
        }
        return nil
    }
}
