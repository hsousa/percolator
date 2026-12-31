import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #630: each hub event is encoded once per form, whatever the number of connections sending it.
@Suite(.timeLimit(.minutes(1))) struct SharedEventTests {
    static let host = HostID(rawValue: "t")
    static let project = ProjectID(host: host, local: "p")
    static let tabID = BrowserTabID(host: host, local: "b")
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: project, name: "s", workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1),
        browserTabs: [BrowserTab(id: tabID, url: "u", loading: true, contextID: 3)]
    )

    static func decoded(_ frame: Frame?) throws -> SequencedEvent? {
        guard let frame, case let .event(event) = try Envelope(frame: frame) else { return nil }
        return event
    }

    static func frame(
        _ shared: SharedEvent, remote: Bool = false, scoped: Bool = false, unverifiedLocal: Bool = false, hidesInvitation: Bool = false,
        device: String? = nil
    ) throws -> Frame? {
        try DaemonServer.eventFrame(
            shared, remote: remote, scoped: scoped, unverifiedLocal: unverifiedLocal, hidesInvitation: hidesInvitation, deviceID: { device })
    }

    @Test func everySharedSubscriberGetsOneEventEncodedOnce() async throws {
        let hub = EventHub()
        let streams = (0 ..< 3).map { _ in hub.subscribeShared() }
        hub.publish(.sessionUpserted(Self.session))

        var frames: [Frame] = []
        var received: [SharedEvent] = []
        for stream in streams {
            var iterator = stream.makeAsyncIterator()
            let shared = try #require(await iterator.next())
            received.append(shared)
            frames.append(try #require(try Self.frame(shared)))
        }
        #expect(received.allSatisfy { $0 === received[0] }, "one object per event, shared by every connection")
        #expect(received[0].encodeCount == 1, "three local connections, one encode")
        #expect(Set(frames.map(\.payload)).count == 1)
        #expect(try Self.decoded(frames[0]) == SequencedEvent(seq: 1, event: .sessionUpserted(Self.session)))
    }

    @Test func remoteToolAndUnverifiedConnectionsShareTheFormWithoutBrowserContext() throws {
        let shared = SharedEvent(SequencedEvent(seq: 4, event: .sessionUpserted(Self.session)))
        let stripped = SequencedEvent(seq: 4, event: .sessionUpserted(Self.session.withoutBrowserContext))
        #expect(try Self.decoded(try Self.frame(shared, remote: true)) == stripped)
        #expect(try Self.decoded(try Self.frame(shared, scoped: true)) == stripped)
        #expect(try Self.decoded(try Self.frame(shared, unverifiedLocal: true)) == stripped)
        #expect(try Self.decoded(try Self.frame(shared)) == SequencedEvent(seq: 4, event: .sessionUpserted(Self.session)))
        #expect(shared.encodeCount == 2, "one encode per form")
    }

    @Test func perConnectionFormsAreEncodedForTheirConnectionOnly() throws {
        let devices = [Device(id: "d-a", name: "A", publicKey: "k", addedAt: Date(timeIntervalSince1970: 1))]
        let shared = SharedEvent(SequencedEvent(seq: 2, event: .devicesUpdated(devices)))
        var marked = devices
        marked[0].isCurrent = true
        #expect(try Self.decoded(try Self.frame(shared, remote: true, device: "d-a")) == SequencedEvent(seq: 2, event: .devicesUpdated(marked)))
        #expect(try Self.decoded(try Self.frame(shared, remote: true, device: "d-b")) == SequencedEvent(seq: 2, event: .devicesUpdated(devices)))
        #expect(shared.encodeCount == 0, "a device's own list is never cached for another")
        #expect(try Self.decoded(try Self.frame(shared)) == SequencedEvent(seq: 2, event: .devicesUpdated(devices)))
        #expect(shared.encodeCount == 1)
    }

    @Test func anUnverifiedLocalConnectionGetsNoViewerEvents() throws {
        let viewer = BrowserViewerEvent(sessionID: Self.session.id, tabID: Self.tabID, kind: .cursor(2))
        let shared = SharedEvent(SequencedEvent(seq: 1, event: .browserViewer(viewer)))
        #expect(try Self.frame(shared, unverifiedLocal: true) == nil)
        #expect(try Self.decoded(try Self.frame(shared)) == SequencedEvent(seq: 1, event: .browserViewer(viewer)))
    }

    /// #1644: what the person wrote and the page's text; #1682: where an agent acts on it. A remote connection needs the session's topic for them.
    @Test(arguments: [
        Event.browserNotes(BrowserNotes(sessionID: session.id, tabID: tabID, notes: [])),
        .simulatorNotes(SimulatorNotes(sessionID: session.id, tabID: SimulatorTabID(host: session.id.host, local: "m"), notes: [])),
        .browserAgentPointer(BrowserAgentPointerEvent(
            sessionID: session.id, tabID: tabID, pointer: BrowserAgentPointer(kind: .move, x: 0.5, y: 0.5)!)),
        .browserSectionAction(BrowserSectionAction(sessionID: session.id, tabID: tabID, item: BrowserIssueSectionTests.issue)),
    ])
    func notesNeedAKnownPersonAndTheSessionsTopic(notes: Event) throws {
        let shared = SharedEvent(SequencedEvent(seq: 1, event: notes))
        #expect(DaemonServer.showsBrowserPage(notes))
        #expect(try Self.frame(shared, unverifiedLocal: true) == nil)
        #expect(try Self.decoded(try Self.frame(shared, remote: true)) == SequencedEvent(seq: 1, event: notes))
        #expect(DaemonServer.topicOwner(of: notes) == Self.session.id)
    }

    @Test func anOverflowingSharedSubscriberIsCutOffAlone() async {
        let hub = EventHub()
        let slow = hub.subscribeShared(capacity: 1)
        let plain = hub.subscribe()
        var other = Self.session
        other.id = SessionID(host: Self.host, local: "other")
        hub.publish(.sessionUpserted(Self.session))
        hub.publish(.sessionUpserted(other))
        var iterator = slow.makeAsyncIterator()
        #expect(await iterator.next()?.sequenced.seq == 1)
        #expect(await iterator.next() == nil)
        var plainIterator = plain.makeAsyncIterator()
        #expect(await plainIterator.next()?.seq == 1)
        #expect(await plainIterator.next()?.seq == 2)
    }
}
