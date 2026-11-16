import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct SlotJobWindowModelTests {
    typealias F = HostFixtures
    static let job = "xcode:7"
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let meta = SlotTimelineMeta(pool: "xcode", seq: 7, pid: 42, label: "test", project: "snout", worktree: "/w/snt-1", enqueuedAt: t0)

    static func event(_ seconds: TimeInterval, _ kind: String, output: String? = nil, exit: Int32? = nil) -> SlotTimelineEvent {
        SlotTimelineEvent(at: t0.addingTimeInterval(seconds), kind: kind, output: output, exit: exit)
    }

    static func snapshot(
        _ job: String = job, events: [SlotTimelineEvent] = [event(0, "queued"), event(1, "admitted", output: "captured")],
        lines: [String] = ["Compiling…"], ended: Bool = false, exit: Int32? = nil
    ) -> SlotTimelineSnapshot {
        SlotTimelineSnapshot(jobID: job, followID: 1, meta: meta, events: events, samples: [], lines: lines, ended: ended, exit: exit)
    }

    /// Shared timelines over `source`; their reconnect back-off sleeps on `clock`.
    static func registry(_ source: FakeSlotTimelineSource, clock: ManualClock) -> SlotTimelineRegistry {
        SlotTimelineRegistry { job in
            SlotTimeline(jobID: job, source: { source }, sleep: { try await clock.sleep(for: $0) })
        }
    }

    static func model(
        _ job: String = job, host: HostRef = .local, registry: SlotTimelineRegistry?, source: FakeSlotTimelineSource, clock: ManualClock
    ) -> SlotJobWindowModel {
        SlotJobWindowModel(id: SlotJobWindowID(host: host, jobID: job), registry: registry, source: { source }, clock: clock)
    }

    // MARK: Identity

    @Test func aWindowIsOnePerHostAndJob() throws {
        let local = SlotJobWindowID(host: .local, jobID: Self.job)
        #expect(local == SlotJobWindowID(host: .local, jobID: Self.job))
        #expect(Set([local, SlotJobWindowID(host: .local, jobID: Self.job)]).count == 1)
        let remote = SlotJobWindowID(host: .remote("studio"), jobID: Self.job)
        #expect(remote != local)
        #expect(SlotJobWindowID(host: .local, jobID: "xcode:8") != local)
        // The value is what a restored or reopened window carries.
        let decoded = try JSONDecoder().decode(SlotJobWindowID.self, from: JSONEncoder().encode(remote))
        #expect(decoded == remote)
    }

    @Test func twoWindowsOfOneJobShareOneFollowAndAnotherJobHasItsOwn() async {
        let source = FakeSlotTimelineSource()
        let clock = ManualClock()
        let registry = Self.registry(source, clock: clock)
        let first = Self.model(registry: registry, source: source, clock: clock)
        let second = Self.model(registry: registry, source: source, clock: clock)
        let other = Self.model("xcode:8", registry: registry, source: source, clock: clock)
        first.open()
        second.open()
        other.open()
        #expect(first.timeline != nil)
        #expect(first.timeline === second.timeline)
        #expect(other.timeline !== first.timeline)
        #expect(await F.eventually { source.follows.sorted() == ["xcode:7", "xcode:8"] })
        first.close()
        #expect(registry.existing(Self.job) != nil, "the other window still holds it")
        second.close()
        other.close()
        #expect(registry.existing(Self.job) == nil)
        #expect(await F.eventually { Set(source.unfollows) == ["xcode:7", "xcode:8"] })
    }

    @Test func openingTwiceTakesOneLease() async {
        let source = FakeSlotTimelineSource()
        let clock = ManualClock()
        let registry = Self.registry(source, clock: clock)
        let model = Self.model(registry: registry, source: source, clock: clock)
        model.open()
        model.open()
        model.close()
        #expect(registry.existing(Self.job) == nil)
        model.close()
    }

    /// A window shown again after it disappeared takes its lease back and follows anew.
    @Test func reopeningAfterCloseFollowsAgain() async {
        let source = FakeSlotTimelineSource()
        let clock = ManualClock()
        let registry = Self.registry(source, clock: clock)
        let model = Self.model(registry: registry, source: source, clock: clock)
        model.open()
        #expect(await F.eventually { source.follows == [Self.job] })
        model.close()
        #expect(registry.existing(Self.job) == nil)
        #expect(await F.eventually { source.unfollows == [Self.job] })
        model.open()
        #expect(registry.existing(Self.job) != nil)
        #expect(model.refresh != nil)
        #expect(await F.eventually { source.follows == [Self.job, Self.job] })
        model.close()
    }

    // MARK: States

    @Test func aRunningJobShowsItsOutputThenFreezesOnItsExit() async throws {
        let source = FakeSlotTimelineSource()
        source.setSnapshot(Self.snapshot())
        let clock = ManualClock()
        let model = Self.model(registry: Self.registry(source, clock: clock), source: source, clock: clock)
        model.open()
        #expect(await F.eventually { model.timeline?.phase == .live })
        #expect(model.detail(now: Self.t0.addingTimeInterval(60)).status == .running)
        #expect(model.timeline?.lines == ["Compiling…"])
        source.push(SlotTimelineDelta(jobID: Self.job, followID: 1, events: [Self.event(90, "exit", exit: 1)], lines: ["error: boom"], ended: true, exit: 1))
        #expect(await F.eventually { model.timeline?.ended == true })
        let early = model.detail(now: Self.t0.addingTimeInterval(100))
        let late = model.detail(now: Self.t0.addingTimeInterval(9_000))
        #expect(early.status == .exited(1))
        #expect(early == late, "an ended run doesn't move with the clock")
        #expect(model.timeline?.lines == ["Compiling…", "error: boom"])
        #expect(await F.eventually { source.unfollows == [Self.job] }, "an ended run lets go of the daemon's follow")
        model.close()
    }

    @Test func aQueuedJobWaits() async {
        let source = FakeSlotTimelineSource()
        source.setSnapshot(Self.snapshot(events: [Self.event(0, "queued")], lines: []))
        let clock = ManualClock()
        let model = Self.model(registry: Self.registry(source, clock: clock), source: source, clock: clock)
        model.open()
        #expect(await F.eventually { model.timeline?.phase == .live })
        let detail = model.detail(now: Self.t0.addingTimeInterval(30))
        #expect(detail.status == .waiting)
        #expect(detail.notices == [.waiting])
        model.close()
    }

    @Test func aTerminalRunSaysOutputIsNotCaptured() async {
        let source = FakeSlotTimelineSource()
        source.setSnapshot(Self.snapshot(events: [Self.event(0, "queued"), Self.event(1, "admitted", output: "notCaptured")], lines: []))
        let clock = ManualClock()
        let model = Self.model(registry: Self.registry(source, clock: clock), source: source, clock: clock)
        model.open()
        #expect(await F.eventually { model.timeline?.phase == .live })
        #expect(model.detail(now: Self.t0).notices == [.outputNotCaptured])
        model.close()
    }

    @Test func noTimelineIsUnavailable() async {
        let source = FakeSlotTimelineSource()
        source.failFollows(with: ProtocolError(code: .notFound, message: "no timeline for xcode:7"))
        let clock = ManualClock()
        let model = Self.model(registry: Self.registry(source, clock: clock), source: source, clock: clock)
        model.open()
        #expect(await F.eventually { model.timeline?.phase == .unavailable("no timeline for xcode:7") })
        #expect(model.detail(now: Self.t0).status == .unavailable("no timeline for xcode:7"))
        model.close()
    }

    /// A job with no timeline never has children: no `slots.timelines` refresh for it.
    @Test func noTimelineLoadsNoChildren() async {
        let source = FakeSlotTimelineSource()
        source.failFollows(with: ProtocolError(code: .notFound, message: "no timeline"))
        let clock = ManualClock()
        let model = Self.model(registry: Self.registry(source, clock: clock), source: source, clock: clock)
        model.open()
        #expect(await F.eventually { model.timeline?.phase == .unavailable("no timeline") })
        // The refresh's first pass may have loaded once (and slept) before the follow failed; then it stops.
        if await F.eventually(timeout: .milliseconds(200), { clock.sleeperCount == 1 }) {
            clock.advance(by: SlotJobWindowModel.childrenInterval)
        }
        await model.refresh?.value
        #expect(source.runLoads <= 1)
        #expect(clock.sleeperCount == 0)
        model.close()
    }

    @Test func theTitleComesFromTheMetaAlone() async {
        let source = FakeSlotTimelineSource()
        source.setSnapshot(Self.snapshot())
        let clock = ManualClock()
        let model = Self.model(registry: Self.registry(source, clock: clock), source: source, clock: clock)
        #expect(model.title == Self.job)
        model.open()
        #expect(await F.eventually { model.title == "test" })
        model.close()
    }

    @Test func aCrashedHolderEndedWithoutExit() async {
        let source = FakeSlotTimelineSource()
        source.setSnapshot(Self.snapshot(ended: true))
        let clock = ManualClock()
        let model = Self.model(registry: Self.registry(source, clock: clock), source: source, clock: clock)
        model.open()
        #expect(await F.eventually { model.timeline?.ended == true })
        #expect(model.detail(now: Self.t0).status == .endedWithoutExit(nil))
        model.close()
    }

    @Test func aLostConnectionKeepsTheContentAndSaysSoUntilItIsBack() async {
        let source = FakeSlotTimelineSource()
        source.setSnapshot(Self.snapshot())
        let clock = ManualClock()
        let model = Self.model(registry: Self.registry(source, clock: clock), source: source, clock: clock)
        model.open()
        #expect(await F.eventually { model.timeline?.phase == .live })
        source.finish(job: Self.job)
        #expect(await F.eventually { model.timeline?.phase == .reconnecting })
        let lost = model.detail(now: Self.t0.addingTimeInterval(10))
        #expect(lost.status == .running)
        #expect(lost.notices.contains(.connectionLost))
        #expect(model.timeline?.lines == ["Compiling…"])
        // The back-off ends: the new snapshot replaces everything and the notice goes.
        await clock.waitForSleepers(2)
        clock.advance(by: .seconds(60))
        #expect(await F.eventually { model.timeline?.phase == .live })
        #expect(!model.detail(now: Self.t0).notices.contains(.connectionLost))
        model.close()
    }

    @Test func aGoneHostIsUnavailableAndFollowsNothing() async {
        let source = FakeSlotTimelineSource()
        let clock = ManualClock()
        let model = Self.model(host: .remote("studio"), registry: nil, source: source, clock: clock)
        model.open()
        #expect(model.isHostMissing)
        #expect(model.timeline == nil)
        #expect(model.detail(now: Self.t0).status == .unavailable(SlotJobWindowModel.hostMissingMessage))
        #expect(model.refresh == nil)
        model.close()
        #expect(source.follows.isEmpty)
        #expect(source.runLoads == 0)
    }

    // MARK: Children

    @Test func childrenLoadOnOpenRefreshWhileLiveAndOnceAfterTheEnd() async {
        let source = FakeSlotTimelineSource()
        source.setSnapshot(Self.snapshot())
        let child = SlotTimelineSummary(jobID: "vm:3", pool: "vm", label: "ui", parent: "xcode-7-42", ended: false)
        let stranger = SlotTimelineSummary(jobID: "vm:4", pool: "vm", parent: "xcode-7-1", ended: false)
        source.setRuns([child, stranger])
        let clock = ManualClock()
        let model = Self.model(registry: Self.registry(source, clock: clock), source: source, clock: clock)
        model.open()
        #expect(await F.eventually { model.children.map(\.jobID) == ["vm:3"] })
        #expect(source.runLoads == 1)
        await clock.waitForSleepers(1)
        clock.advance(by: SlotJobWindowModel.childrenInterval)
        #expect(await F.eventually { source.runLoads == 2 })
        source.push(SlotTimelineDelta(jobID: Self.job, followID: 1, events: [Self.event(50, "exit", exit: 0)], ended: true, exit: 0))
        #expect(await F.eventually { model.timeline?.ended == true })
        await clock.waitForSleepers(1)
        clock.advance(by: SlotJobWindowModel.childrenInterval)
        #expect(await F.eventually { source.runLoads == 3 })
        await model.refresh?.value
        #expect(clock.sleeperCount == 0, "no refresh after the one following the end")
        model.close()
    }

    @Test func closingStopsTheRefresh() async {
        let source = FakeSlotTimelineSource()
        source.setSnapshot(Self.snapshot())
        let clock = ManualClock()
        let model = Self.model(registry: Self.registry(source, clock: clock), source: source, clock: clock)
        model.open()
        await clock.waitForSleepers(1)
        let refresh = model.refresh
        model.close()
        await refresh?.value
        #expect(model.refresh == nil)
        #expect(source.runLoads == 1)
    }
}
