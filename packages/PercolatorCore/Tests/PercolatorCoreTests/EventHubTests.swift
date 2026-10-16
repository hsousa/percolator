import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct EventHubTests {
    @Test func everySubscriberGetsSequencedEvents() async {
        let hub = EventHub()
        let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)
        let first = await hub.subscribe()
        let second = await hub.subscribe()
        await hub.publish(.projectUpserted(project))
        await hub.publish(.projectUpserted(project))

        var a = first.makeAsyncIterator()
        var b = second.makeAsyncIterator()
        #expect(await a.next()?.seq == 1)
        #expect(await a.next()?.seq == 2)
        #expect(await b.next() == SequencedEvent(seq: 1, event: .projectUpserted(project)))
    }
}
