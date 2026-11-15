import AppKit
import Foundation
@testable import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The table applying `IncrementalTranscript` output by its change hint (#628): same items as a full diff, a streamed
/// chunk compares the same few items at 200 and 2,000 rows, and anything that breaks the chain diffs everything.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptTableIncrementalTests {
    typealias Fixtures = IncrementalTranscriptTests

    static func input(_ rows: TranscriptRows, showsLoadEarlier: Bool = false) -> TranscriptTableCoordinator.Input {
        TranscriptTableCoordinator.Input(
            rows: rows, isTurnActive: true, retry: nil, showsLoadEarlier: showsLoadEarlier, isLoadingOlder: false,
            loadOlder: showsLoadEarlier ? { @MainActor @Sendable in false } : nil, followRequest: 0, jumpRequest: 0, openTask: nil, taskKeys: [:],
            messageActionContext: MessageActionContext(), providerInfo: nil, linkPreviewer: nil, transcriptAttachments: nil,
            transcriptFiles: nil
        )
    }

    static func makeCoordinator() -> TranscriptTableCoordinator {
        let coordinator = TranscriptTableCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        return coordinator
    }

    /// The table's items, versions and index are what the rows say, as a fresh full apply would make them.
    static func expectConsistent(_ coordinator: TranscriptTableCoordinator, _ rows: TranscriptRows, showsLoadEarlier: Bool = false,
                                 sourceLocation: SourceLocation = #_sourceLocation) {
        let expected = TranscriptItem.items(rows: rows, showsLoadEarlier: showsLoadEarlier)
        #expect(coordinator.items == expected, sourceLocation: sourceLocation)
        #expect(coordinator.versions == expected.map(\.contentVersion), sourceLocation: sourceLocation)
        #expect(coordinator.indexByID == Dictionary(uniqueKeysWithValues: expected.enumerated().map { ($1.id, $0) }), sourceLocation: sourceLocation)
    }

    static func conversation(exchanges: Int) -> Fixtures.Driver {
        var driver = Fixtures.Driver()
        for exchange in 0 ..< exchanges {
            driver.apply(Fixtures.user("u\(exchange)"))
            driver.apply(Fixtures.start("m\(exchange)"))
            driver.apply(Fixtures.final("m\(exchange)", [.text("a"), Fixtures.tool("t\(exchange)"), .text("b"), Fixtures.tool("r\(exchange)")]))
            driver.apply(Fixtures.result("t\(exchange)"))
            driver.apply(Fixtures.turn())
        }
        driver.apply(Fixtures.user("now"))
        driver.apply(Fixtures.start("live"))
        driver.apply(Fixtures.block("live", 0, .text("")))
        driver.activity = AgentActivity(isTurnActive: true)
        driver.publish()
        return driver
    }

    @Test func aStreamedChunkComparesTheSameItemsAt200And2000Rows() {
        func compared(exchanges: Int) -> Int {
            var driver = Self.conversation(exchanges: exchanges)
            let transcript = IncrementalTranscript()
            let coordinator = Self.makeCoordinator()
            coordinator.update(Self.input(driver.build(transcript)))
            let before = coordinator.counters.itemsCompared
            driver.apply(Fixtures.delta("live", 0, "chunk"))
            driver.publish()
            let rows = driver.build(transcript)
            coordinator.update(Self.input(rows))
            Self.expectConsistent(coordinator, rows)
            #expect(rows.count > exchanges * 5)
            defer { coordinator.dismantle() }
            return coordinator.counters.itemsCompared - before
        }
        let short = compared(exchanges: 40)
        let long = compared(exchanges: 400)
        #expect(short == long)
        #expect(short <= 3)
    }

    @Test func everyStepOfAConversationLandsAsAFullApplyWould() {
        var driver = Fixtures.Driver()
        let transcript = IncrementalTranscript()
        let coordinator = Self.makeCoordinator()
        defer { coordinator.dismantle() }
        func step(_ events: AgentEvent..., activity: AgentActivity? = nil) {
            for event in events { driver.apply(event) }
            if let activity { driver.activity = activity }
            driver.publish()
            let rows = driver.build(transcript)
            coordinator.update(Self.input(rows))
            Self.expectConsistent(coordinator, rows)
        }
        step(Fixtures.user("u1"), activity: AgentActivity(isTurnActive: true))
        step(Fixtures.start("m1"), Fixtures.block("m1", 0, .text("")))
        step(Fixtures.delta("m1", 0, "Hel"))
        step(Fixtures.block("m1", 1, Fixtures.tool("t1")))
        step(Fixtures.result("t1"))
        step(Fixtures.final("m1", [.text("Hello"), Fixtures.tool("t1")]))
        step(.queueChanged(PromptQueue(items: [QueuedPrompt(id: "q", text: "later", queuedAt: driver.now)], paused: false)))
        step(Fixtures.turn(), activity: AgentActivity())
        step(.queueChanged(PromptQueue()), Fixtures.user("u2"), activity: AgentActivity(isTurnActive: true))
        step(Fixtures.start("m2"), Fixtures.block("m2", 0, .text("again")))
        // An old tool's result: a row in the middle changes in place.
        step(Fixtures.result("t1", error: true))
        // A block that changes kind in place (padding text -> a tool call): another id at the same place.
        step(Fixtures.delta("m1", 3, "pad"), Fixtures.user("u3"))
        step(Fixtures.block("m1", 3, Fixtures.tool("t3")))
        #expect(coordinator.indexByID["t3"] != nil && coordinator.indexByID["m1#3"] == nil)
    }

    @Test func aMissedOutputOrAnotherLeadingItemDiffsEverything() {
        var driver = Self.conversation(exchanges: 20)
        let transcript = IncrementalTranscript()
        let coordinator = Self.makeCoordinator()
        defer { coordinator.dismantle() }
        let first = driver.build(transcript)
        coordinator.update(Self.input(first))
        var compared = coordinator.counters.itemsCompared

        // The same output again: nothing to compare.
        coordinator.update(Self.input(first))
        #expect(coordinator.counters.itemsCompared == compared)

        // An output the table never saw: the next one's hint names it, so everything is compared.
        driver.apply(Fixtures.delta("live", 0, "a"))
        driver.publish()
        _ = driver.build(transcript)
        driver.apply(Fixtures.delta("live", 0, "b"))
        driver.publish()
        let skipped = driver.build(transcript)
        coordinator.update(Self.input(skipped))
        Self.expectConsistent(coordinator, skipped)
        #expect(coordinator.counters.itemsCompared - compared == skipped.count + 1)
        compared = coordinator.counters.itemsCompared

        // Load earlier appears: the items shift by one, so the hint can't be used.
        driver.apply(Fixtures.delta("live", 0, "c"))
        driver.publish()
        let shifted = driver.build(transcript)
        coordinator.update(Self.input(shifted, showsLoadEarlier: true))
        Self.expectConsistent(coordinator, shifted, showsLoadEarlier: true)
        #expect(coordinator.counters.itemsCompared - compared == shifted.count + 2)
        compared = coordinator.counters.itemsCompared

        // With it in place, the next chunk uses the hint again.
        driver.apply(Fixtures.delta("live", 0, "d"))
        driver.publish()
        let next = driver.build(transcript)
        coordinator.update(Self.input(next, showsLoadEarlier: true))
        Self.expectConsistent(coordinator, next, showsLoadEarlier: true)
        #expect(coordinator.counters.itemsCompared - compared <= 3)

        // Rows from elsewhere (no generation) always diff in full.
        let plain = TranscriptRows(Array(next))
        coordinator.update(Self.input(plain, showsLoadEarlier: true))
        Self.expectConsistent(coordinator, plain, showsLoadEarlier: true)
    }
}
