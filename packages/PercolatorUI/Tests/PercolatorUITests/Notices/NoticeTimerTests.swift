import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct NoticeTimerTests {
    private let clock = ManualClock()

    private func connection(progress: Bool) -> Notice {
        Notice(.connection, progress ? .info : .warning, host: .local, title: "c", showsProgress: progress)
    }

    private func restored(_ occurrence: String = "1") -> Notice {
        Notice(.terminalRestored, .info, title: "r", isEvent: true, occurrence: occurrence)
    }

    @Test func progressSettlesOnlyAfterItsDelay() async {
        let timer = NoticeTimer(clock: clock)
        timer.follow([connection(progress: true)])
        #expect(timer.settled.isEmpty)
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(900))
        #expect(timer.settled.isEmpty)
        clock.advance(by: .milliseconds(100))
        #expect(await waitUntil { timer.settled == [.connection] })
    }

    /// The words of a spinner change ("Reconnecting…", "Restarting…"): the wait goes on, it doesn't start over.
    @Test func aChangedProgressNoticeKeepsItsWait() async {
        let timer = NoticeTimer(clock: clock)
        timer.follow([connection(progress: true)])
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(600))
        var other = connection(progress: true)
        other.title = "other"
        timer.follow([other])
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(400))
        #expect(await waitUntil { timer.settled == [.connection] })
    }

    @Test func aShortDropNeverSettlesAndTheNextWaitsAgain() async {
        let timer = NoticeTimer(clock: clock)
        timer.follow([connection(progress: true)])
        await clock.waitForSleepers()
        timer.follow([])
        #expect(await waitUntil { clock.sleeperCount == 0 })
        clock.advance(by: .seconds(5))
        #expect(timer.settled.isEmpty)
        timer.follow([connection(progress: true)])
        #expect(timer.settled.isEmpty)
    }

    /// Start Daemon: the stopped notice turns into "Starting…" and must not blink away for a second.
    @Test func aNoticeAlreadyShownStaysWhenItTurnsIntoProgress() {
        let timer = NoticeTimer(clock: clock)
        timer.follow([connection(progress: false)])
        #expect(timer.settled == [.connection])
        timer.follow([connection(progress: true)])
        #expect(timer.settled == [.connection])
        timer.follow([])
        #expect(timer.settled.isEmpty)
    }

    /// A replaced daemon's drain spins for hours beside its Restart Now: something to do shows at once.
    @Test func progressWithAnActionShowsAtOnce() {
        let timer = NoticeTimer(clock: clock)
        var notice = connection(progress: true)
        notice.actions = [.init(id: "a", title: "Restart Now")]
        timer.follow([notice])
        #expect(timer.settled == [.connection])
        #expect(NoticeArrangement([notice], settled: []).top == notice)
    }

    @Test func aReadEventLeavesOnce() async {
        let timer = NoticeTimer(clock: clock)
        var left: [String] = []
        timer.read([restored()]) { left.append($0.occurrence) }
        // Drawn again by a later body: the same reading.
        timer.read([restored()]) { left.append($0.occurrence) }
        await clock.waitForSleepers()
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .seconds(19))
        #expect(left.isEmpty)
        clock.advance(by: .seconds(1))
        #expect(await waitUntil { left == ["1"] })
    }

    @Test func anEventHiddenBehindAnotherIsNotBeingRead() async {
        let timer = NoticeTimer(clock: clock)
        var left = 0
        timer.read([restored()]) { _ in left += 1 }
        await clock.waitForSleepers()
        timer.read([connection(progress: false)]) { _ in left += 1 }
        #expect(await waitUntil { clock.sleeperCount == 0 })
        clock.advance(by: .seconds(60))
        #expect(left == 0)
    }

    @Test func theNextOccurrenceIsReadFromItsOwnStart() async {
        let timer = NoticeTimer(clock: clock)
        var left: [String] = []
        timer.read([restored("1")]) { left.append($0.occurrence) }
        await clock.waitForSleepers()
        clock.advance(by: .seconds(15))
        timer.read([restored("2")]) { left.append($0.occurrence) }
        #expect(await waitUntil { clock.sleeperCount == 1 })
        clock.advance(by: .seconds(15))
        #expect(left.isEmpty)
        clock.advance(by: .seconds(5))
        #expect(await waitUntil { left == ["2"] })
    }

    @Test func whatNeedsThePersonIsNeverTimed() {
        let timer = NoticeTimer(clock: clock)
        timer.read([connection(progress: false), Notice(.panelAction, .warning, title: "p", isEvent: true)]) { _ in }
        #expect(clock.sleeperCount == 0)
    }

    @Test func stoppingCancelsEveryWait() async {
        let timer = NoticeTimer(clock: clock)
        timer.follow([connection(progress: true)])
        timer.read([restored()]) { _ in }
        await clock.waitForSleepers(2)
        timer.stop()
        #expect(await waitUntil { clock.sleeperCount == 0 })
    }
}
