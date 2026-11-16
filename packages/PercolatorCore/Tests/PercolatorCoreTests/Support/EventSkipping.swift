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

    /// `nextSkippingSidebar`, also skipping a project upsert carrying worktree pool counts (#750): those are published
    /// from a task after each pool change, so their place among other events isn't fixed.
    mutating func nextSkippingSidebarAndPoolCounts() async -> SequencedEvent? {
        while let event = await nextSkippingSidebar() {
            if case .projectUpserted(let project) = event.event, project.worktreePool != nil { continue }
            return event
        }
        return nil
    }
}
