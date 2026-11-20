import Foundation
import Observation
import Synchronization
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #233: one host's titles typing in, followed from the store's session names; views read it, ticked by its clock.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TitleRevealCenterTests {
    @Observable @MainActor final class Names {
        var value: [SessionID: SessionNameFacts] = [:]
    }

    final class Woke: Sendable {
        let flag = Mutex(false)
    }

    static let id = SessionID(host: HostID(rawValue: "h"), local: "s")

    @Test func anAutoRenameFromTheStoreTypesIn() async {
        let clock = ManualClock()
        let center = TitleRevealCenter(clock: clock)
        let names = Names()
        names.value = [Self.id: SessionNameFacts(name: "New session", pending: true)]
        center.start { names.value }
        #expect(await waitFor { center.observedCount > 0 })
        names.value = [Self.id: SessionNameFacts(name: "Fix login", pending: false)]
        #expect(await waitFor { center.isTyping })
        #expect(center.title(for: Self.id, name: "Fix login", animated: true) == "F")
        #expect(center.title(for: Self.id, name: "Fix login", animated: false) == "Fix login", "motion off: whole")
        clock.advance(by: .milliseconds(240))
        #expect(center.title(for: Self.id, name: "Fix login", animated: true) == "Fix login")
        center.stop()
    }

    /// Each character wakes the views reading the title (its ticker sleeps on the clock to the next one).
    @Test func eachCharacterWakesReaders() async {
        let clock = ManualClock()
        let center = TitleRevealCenter(clock: clock)
        center.observe([Self.id: .init(name: "New session", pending: true)])
        center.observe([Self.id: .init(name: "Fix", pending: false)])
        let woke = Woke()
        withObservationTracking { _ = center.title(for: Self.id, name: "Fix", animated: true) } onChange: { woke.flag.withLock { $0 = true } }
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(30))
        #expect(await waitFor { woke.flag.withLock { $0 } })
        #expect(center.title(for: Self.id, name: "Fix", animated: true) == "Fi")
        center.stop()
    }

    /// Another session's title typing never wakes a row that isn't typing (#634: rows re-run only for their own change).
    @Test func aTitleThatIsntTypingNeverWakesOnTicks() async {
        let clock = ManualClock()
        let center = TitleRevealCenter(clock: clock)
        let other = SessionID(host: HostID(rawValue: "h"), local: "t")
        center.observe([Self.id: .init(name: "New session", pending: true), other: .init(name: "Other", pending: false)])
        center.observe([Self.id: .init(name: "Fix login", pending: false), other: .init(name: "Other", pending: false)])
        let woke = Woke()
        withObservationTracking { _ = center.title(for: other, name: "Other", animated: true) } onChange: { woke.flag.withLock { $0 = true } }
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(30))
        #expect(await waitFor { center.title(for: Self.id, name: "Fix login", animated: true) == "Fi" })
        #expect(!woke.flag.withLock { $0 })
        center.stop()
    }

    /// Sessions changing elsewhere on the host (added, renamed by hand) never wake a title that isn't typing.
    @Test func otherSessionsChangingNeverWakeATitle() {
        let center = TitleRevealCenter(clock: ManualClock())
        let other = SessionID(host: HostID(rawValue: "h"), local: "t")
        center.observe([Self.id: .init(name: "Mine", pending: false)])
        let woke = Woke()
        withObservationTracking { _ = center.title(for: Self.id, name: "Mine", animated: true) } onChange: { woke.flag.withLock { $0 = true } }
        center.observe([Self.id: .init(name: "Mine", pending: false), other: .init(name: "New", pending: true)])
        center.observe([Self.id: .init(name: "Mine", pending: false), other: .init(name: "Renamed", pending: true)])
        #expect(!woke.flag.withLock { $0 })
        center.stop()
    }

    @Test func aManualRenameShowsAtOnceAndStopEndsTheTicker() async {
        let clock = ManualClock()
        let center = TitleRevealCenter(clock: clock)
        center.observe([Self.id: .init(name: "Old", pending: false)])
        center.observe([Self.id: .init(name: "New", pending: false)])
        #expect(!center.isTyping)
        #expect(center.title(for: Self.id, name: "New", animated: true) == "New")
        center.observe([Self.id: .init(name: "Pending", pending: true)])
        center.observe([Self.id: .init(name: "Typed name", pending: false)])
        #expect(center.isTyping)
        await clock.waitForSleepers()
        center.stop()
        #expect(await waitFor { clock.sleeperCount == 0 })
    }
}
