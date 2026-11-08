import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Cancelling a consumer fires `onTermination` on a thread that may race a publisher holding the hub lock.
@Suite(.timeLimit(.minutes(1))) struct HubContentionTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")

    @Test(.timeLimit(.minutes(1))) func eventHubUnsubscribeUnderContentionDrains() async {
        let hub = EventHub()
        let publisher = Task.detached {
            while !Task.isCancelled {
                hub.publish(.projectUpserted(EventHubTests.project))
                await Task.yield()
            }
        }
        for _ in 0 ..< 300 {
            let stream = hub.subscribe(capacity: 8)
            let consumer = Task { for await _ in stream {} }
            await Task.yield()
            consumer.cancel()
        }
        publisher.cancel()
        await publisher.value
        for _ in 0 ..< 500 where hub.subscriberCount > 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(hub.subscriberCount == 0)
    }

    @Test(.timeLimit(.minutes(1))) func conversationHubUnsubscribeUnderContentionDrains() async {
        let hub = ConversationHub()
        let agent = Self.agent
        // An event that adds no items: a subscribe cuts a byte-budgeted window, so a conversation growing by thousands of
        // items would make this about windowing cost rather than the lock race.
        let info = AgentSessionInfo(conversationID: "s", model: nil, cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil)
        let publisher = Task.detached {
            while !Task.isCancelled {
                hub.publish(.sessionStarted(info), for: agent)
                await Task.yield()
            }
        }
        for _ in 0 ..< 300 {
            let (_, stream) = hub.subscribe(agent, capacity: 8)
            let consumer = Task { for await _ in stream {} }
            await Task.yield()
            consumer.cancel()
        }
        publisher.cancel()
        await publisher.value
        for _ in 0 ..< 500 where hub.subscriberCount(agent) > 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(hub.subscriberCount(agent) == 0)
    }

    @Test(.timeLimit(.minutes(1))) func anEndedConversationSubscriberIsDroppedWithoutAPublish() async {
        let hub = ConversationHub()
        let (_, stream) = hub.subscribe(Self.agent)
        let consumer = Task { for await _ in stream {} }
        #expect(hub.subscriberCount(Self.agent) == 1)
        consumer.cancel()
        await consumer.value
        #expect(hub.subscriberCount(Self.agent) == 0)
    }

    @Test(.timeLimit(.minutes(1))) func anEndedEventSubscriberIsDroppedWithoutAPublish() async {
        let hub = EventHub()
        let stream = hub.subscribe()
        let consumer = Task { for await _ in stream {} }
        #expect(hub.subscriberCount == 1)
        consumer.cancel()
        await consumer.value
        #expect(hub.subscriberCount == 0)
    }
}
