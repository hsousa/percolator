import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct EventHubTests {
    static let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)

    @Test func eachHubHasItsOwnStableEpoch() {
        let first = EventHub()
        let second = EventHub()
        #expect(!first.epoch.isEmpty)
        let before = first.epoch
        first.publish(.projectUpserted(Self.project))
        #expect(first.epoch == before)
        #expect(first.epoch != second.epoch)
    }

    @Test func everySubscriberGetsSequencedEvents() async {
        let hub = EventHub()
        #expect(hub.lastSeq == 0)
        let first = hub.subscribe()
        let second = hub.subscribe()
        hub.publish(.projectUpserted(Self.project))
        let published = hub.publish(.projectUpserted(Self.project))
        #expect(published.seq == 2)
        #expect(hub.lastSeq == 2)

        var a = first.makeAsyncIterator()
        var b = second.makeAsyncIterator()
        #expect(await a.next()?.seq == 1)
        #expect(await a.next()?.seq == 2)
        #expect(await b.next() == SequencedEvent(seq: 1, event: .projectUpserted(Self.project)))
    }

    @Test func overflowingSubscriberIsCutOff() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 2)
        for _ in 0 ..< 3 {
            hub.publish(.projectUpserted(Self.project))
        }
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.seq == 1)
        #expect(await iterator.next()?.seq == 2)
        #expect(await iterator.next() == nil)
        #expect(hub.subscriberCount == 0)
    }

    @Test func endedSubscriptionsAreRemoved() async {
        let hub = EventHub()
        do {
            let stream = hub.subscribe()
            _ = stream
        }
        // onTermination runs when the stream is released.
        #expect(hub.subscriberCount == 0)
    }
}
