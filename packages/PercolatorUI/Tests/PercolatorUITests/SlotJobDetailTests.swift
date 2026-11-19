import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SlotJobDetailTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    static func meta(label: String = "test", command: String = "xcodebuild test", weight: Int = 1, parent: String? = nil) -> SlotTimelineMeta {
        SlotTimelineMeta(
            pool: "xcode", seq: 7, pid: 4242, label: label, command: command, project: "snout", worktree: "/w/snout/snt-1",
            weight: weight, enqueuedAt: t0, parent: parent)
    }

    static func event(_ seconds: TimeInterval, _ kind: String, name: String? = nil, result: String? = nil, suite: Bool? = nil,
                      output: String? = nil, message: String? = nil, path: String? = nil, exit: Int32? = nil, ran: Double? = nil) -> SlotTimelineEvent {
        SlotTimelineEvent(
            at: at(seconds), kind: kind, message: message, output: output, name: name, result: result, suite: suite, path: path,
            exit: exit, seconds: ran)
    }

    static func detail(
        phase: SlotTimeline.Phase = .live, meta: SlotTimelineMeta? = meta(), events: [SlotTimelineEvent], linesSkipped: Bool = false,
        exit: Int32? = nil, now: TimeInterval = 600
    ) -> SlotJobDetail {
        SlotJobDetail(jobID: "xcode:7", phase: phase, meta: meta, events: events, linesSkipped: linesSkipped, exit: exit, now: at(now))
    }

    // MARK: Status and states

    @Test func beforeTheSnapshotItIsLoading() {
        let detail = Self.detail(phase: .loading, meta: nil, events: [])
        #expect(detail.status == .loading)
        #expect(detail.title == "xcode:7")
        #expect(detail.location == nil)
        #expect(!detail.isEnded)
    }

    @Test func noTimelineIsUnavailableWithTheDaemonsMessage() {
        let detail = Self.detail(phase: .unavailable("no timeline for xcode:7"), meta: nil, events: [])
        #expect(detail.status == .unavailable("no timeline for xcode:7"))
        #expect(detail.notices.isEmpty)
    }

    @Test func aQueuedJobWaitsAndShowsOnlyEvents() {
        let detail = Self.detail(events: [Self.event(0, "queued"), Self.event(5, "wait", message: "waiting for a slot")], now: 65)
        #expect(detail.status == .waiting)
        #expect(detail.notices == [.waiting])
        #expect(detail.waited == "1m 05s")
        #expect(detail.ran == nil)
        #expect(detail.rows.map(\.text) == ["Queued", "waiting for a slot"])
    }

    /// #696: the queue's `memoryWait` turns the waiting status and notice into the memory reason; only while waiting.
    @Test func aMemoryHeldJobSaysItWaitsForMemory() {
        let queued = [Self.event(0, "queued")]
        let held = SlotJobDetail(jobID: "xcode:7", phase: .live, meta: Self.meta(), events: queued, linesSkipped: false, exit: nil,
                                 now: Self.at(60), waitReason: .memory(.critical))
        #expect(held.status == .waiting)
        #expect(held.statusText == "Waiting for memory (pressure critical)")
        #expect(held.notices == [.waitingForMemory(.critical)])
        let warn = SlotJobDetail(jobID: "xcode:7", phase: .live, meta: Self.meta(), events: queued, linesSkipped: false, exit: nil,
                                 now: Self.at(60), waitReason: .memory(.warn))
        #expect(warn.statusText == "Waiting for memory (pressure warn)")
        #expect(Self.detail(events: queued).statusText == "Waiting for a slot")
        let running = SlotJobDetail(jobID: "xcode:7", phase: .live, meta: Self.meta(), events: queued + [Self.event(5, "admitted")],
                                    linesSkipped: false, exit: nil, now: Self.at(60), waitReason: .memory(.warn))
        #expect(running.status == .running && running.statusText == "Running" && running.notices.isEmpty)
    }

    /// #815: a job its build folder holds says so and names the holder when the queue lists it.
    @Test func aFolderHeldJobSaysItWaitsForItsBuildFolder() {
        let queued = [Self.event(0, "queued")]
        let held = SlotJobDetail(jobID: "xcode:7", phase: .live, meta: Self.meta(), events: queued, linesSkipped: false, exit: nil,
                                 now: Self.at(60), waitReason: .folder(holder: "snout/snt-2 (build)", running: true))
        #expect(held.status == .waiting)
        #expect(held.statusText == "Waiting for its build folder")
        #expect(held.notices == [.waitingForFolder(holder: "snout/snt-2 (build)", running: true)])
        #expect(held.waitSymbol == "folder.badge.gearshape")
        #expect(SlotJobDetail.Notice.waitingForFolder(holder: "snout/snt-2 (build)", running: true).text
            == "Waiting for its build folder: snout/snt-2 (build) builds in it, and a folder takes one build at a time.")
        #expect(SlotJobDetail.Notice.waitingForFolder(holder: "snout/snt-2 (build)", running: false).text
            == "Waiting for its build folder: snout/snt-2 (build) is ahead in line for it, and a folder takes one build at a time.")
        #expect(SlotJobDetail.Notice.waitingForFolder(holder: nil, running: false).text
            == "Waiting for its build folder: another run builds in it, and a folder takes one build at a time.")
        #expect(SlotJobDetail.Notice.waitingForFolder(holder: nil, running: false).symbol == "folder.badge.gearshape")
        #expect(SlotJobDetail.Notice.waitingForFolder(holder: nil, running: false).id == "waiting-folder")
        #expect(SlotJobDetail.Notice.waitingForMemory(.warn).text.hasPrefix("Waiting for memory: it fits"))
        let running = SlotJobDetail(jobID: "xcode:7", phase: .live, meta: Self.meta(), events: queued + [Self.event(5, "admitted")],
                                    linesSkipped: false, exit: nil, now: Self.at(60), waitReason: .folder(holder: nil, running: false))
        #expect(running.status == .running && running.statusText == "Running" && running.notices.isEmpty)
    }

    @Test func anAdmittedJobRunsAndCountsFromAdmission() {
        let detail = Self.detail(events: [Self.event(0, "queued"), Self.event(20, "admitted", output: "captured")], now: 140)
        #expect(detail.status == .running)
        #expect(detail.notices.isEmpty)
        #expect(detail.waited == "20s")
        #expect(detail.ran == "2m 00s")
    }

    @Test func aTerminalRunSaysOutputIsNotCaptured() {
        let detail = Self.detail(events: [Self.event(0, "queued"), Self.event(1, "admitted", output: "notCaptured")])
        #expect(detail.notices == [.outputNotCaptured])
    }

    @Test func aLostConnectionKeepsTheContentAndSaysSo() {
        let detail = Self.detail(
            phase: .reconnecting, events: [Self.event(0, "queued"), Self.event(1, "admitted", output: "captured")], linesSkipped: true)
        #expect(detail.status == .running)
        #expect(detail.notices == [.connectionLost, .linesSkipped])
    }

    @Test func anExitFreezesOnXcslotsOwnRunTime() {
        let events = [
            Self.event(0, "queued"), Self.event(10, "admitted", output: "captured"), Self.event(100, "exit", exit: 1, ran: 90.4),
        ]
        let early = Self.detail(phase: .ended, events: events, exit: 1, now: 200)
        let late = Self.detail(phase: .ended, events: events, exit: 1, now: 9_000)
        #expect(early.status == .exited(1))
        #expect(early.isEnded)
        #expect(early.ran == "1m 30s")
        #expect(early.waited == "10s")
        #expect(early == late)
        #expect(early.rows.last?.text == "Exited 1")
        #expect(early.rows.last?.isAlert == true)
    }

    @Test func anExitWithoutSecondsCountsToTheExitEvent() {
        let events = [Self.event(0, "queued"), Self.event(10, "admitted"), Self.event(70, "exit", exit: 0)]
        let detail = Self.detail(phase: .ended, events: events, exit: 0, now: 9_000)
        #expect(detail.status == .exited(0))
        #expect(detail.ran == "1m 00s")
        #expect(detail.rows.last?.isAlert == false)
    }

    @Test func endedWithoutAnExitFreezesAtTheLastEventAndNamesTheReason() {
        let yielded = Self.detail(
            phase: .ended, events: [Self.event(0, "queued"), Self.event(10, "admitted"), Self.event(40, "yielded", message: "lease yielded")],
            now: 9_000)
        #expect(yielded.status == .endedWithoutExit("lease yielded"))
        #expect(yielded.ran == "30s")
        let crashed = Self.detail(phase: .ended, events: [Self.event(0, "queued"), Self.event(10, "admitted")], now: 9_000)
        #expect(crashed.status == .endedWithoutExit(nil))
        #expect(crashed.ran == "0s")
        #expect(crashed.notices.isEmpty)
    }

    @Test func aJobEndedWhileWaitingCountsItsWaitToTheEnd() {
        let detail = Self.detail(
            phase: .ended, events: [Self.event(0, "queued"), Self.event(30, "unqueued", message: "queue failed")], now: 9_000)
        #expect(detail.status == .endedWithoutExit("queue failed"))
        #expect(detail.waited == "30s")
        #expect(detail.ran == nil)
        #expect(detail.notices.isEmpty)
    }

    @Test func reconnectingBeforeAnyContentIsStillLoading() {
        let detail = Self.detail(phase: .reconnecting, meta: nil, events: [])
        #expect(detail.status == .loading)
        #expect(detail.statusText == "Loading…")
        #expect(detail.notices == [.connectionLost])
    }

    @Test(arguments: [("yielded", "Yielded the device"), ("gaveUp", "Gave up waiting"), ("unqueued", "Ran unqueued")])
    func anEndingWithoutAMessageNamesItsKind(_ kind: String, _ text: String) {
        let detail = Self.detail(phase: .ended, events: [Self.event(0, "queued"), Self.event(5, kind)])
        #expect(detail.status == .endedWithoutExit(text))
        #expect(detail.rows.last?.text == text)
        #expect(detail.rows.last?.isAlert == (kind == "gaveUp"))
    }

    @Test func droppedEventsOrOutputShowARow() {
        let detail = Self.detail(events: [Self.event(1, "truncated"), Self.event(2, "truncated", message: "test events capped")])
        #expect(detail.rows.map(\.text) == ["Some events or output were dropped", "test events capped"])
        #expect(detail.rows.allSatisfy { !$0.isAlert })
    }

    @Test func testProgressIsEmptyUntilATestReports() {
        #expect(Self.detail(events: [Self.event(1, "admitted")]).tests.isEmpty)
        #expect(!Self.detail(events: [Self.event(1, "test", name: "a()", result: "started")]).tests.isEmpty)
        #expect(!Self.detail(events: [Self.event(1, "test", name: "a()", result: "skipped")]).tests.isEmpty)
    }

    // MARK: Header

    @Test func theHeaderNamesTheRun() {
        let detail = Self.detail(meta: Self.meta(weight: 2), events: [])
        #expect(detail.title == "test")
        #expect(detail.poolTag == "Xcode")
        #expect(detail.multiplier == "×2")
        #expect(detail.location == "snout · snt-1")
        let unlabeled = Self.detail(meta: Self.meta(label: ""), events: [])
        #expect(unlabeled.title == "xcodebuild test")
        #expect(unlabeled.multiplier == nil)
        let bare = Self.detail(meta: Self.meta(label: "", command: ""), events: [])
        #expect(bare.title == "xcode:7")
    }

    @Test func aMissingEnqueueTimeFallsBackToTheQueuedEvent() {
        var meta = Self.meta()
        meta.enqueuedAt = nil
        let detail = Self.detail(meta: meta, events: [Self.event(5, "queued"), Self.event(25, "admitted")], now: 30)
        #expect(detail.waited == "20s")
    }

    @Test func theParentIsItsJobID() {
        #expect(Self.detail(meta: Self.meta(parent: "xcode-3-99"), events: []).parentJobID == "xcode:3")
        #expect(Self.detail(meta: Self.meta(parent: "garbage"), events: []).parentJobID == nil)
        #expect(Self.detail(events: []).parentJobID == nil)
    }

    // MARK: Tests

    @Test func testEventsAreCountedNotListedButFailuresAre() {
        let events = [
            Self.event(0, "queued"), Self.event(1, "admitted"),
            Self.event(2, "test", name: "Suite", result: "started", suite: true),
            Self.event(3, "test", name: "a()", result: "started"),
            Self.event(4, "test", name: "b()", result: "started"),
            Self.event(5, "test", name: "a()", result: "passed"),
            Self.event(6, "test", name: "c()", result: "started"),
            Self.event(7, "test", name: "c()", result: "failed"),
            Self.event(8, "test", name: "d()", result: "skipped"),
            Self.event(9, "test", name: "Suite", result: "failed", suite: true),
        ]
        let detail = Self.detail(events: events)
        #expect(detail.tests.passed == 1)
        #expect(detail.tests.failed == 1)
        #expect(detail.tests.skipped == 1)
        #expect(detail.tests.running == ["b()"])
        #expect(detail.tests.failedNames == ["c()"])
        #expect(detail.rows.map(\.text) == ["Queued", "Admitted", "Failed c()"])
    }

    @Test func aRepeatedTestNameIsTrackedPerStart() {
        let events = [
            Self.event(1, "test", name: "p()", result: "started"), Self.event(2, "test", name: "p()", result: "started"),
            Self.event(3, "test", name: "p()", result: "passed"),
        ]
        #expect(Self.detail(events: events).tests.running == ["p()"])
    }

    @Test func anEndedRunHasNothingRunning() {
        let events = [Self.event(1, "admitted"), Self.event(2, "test", name: "a()", result: "started"), Self.event(3, "exit", exit: 1)]
        let detail = Self.detail(phase: .ended, events: events, exit: 1)
        #expect(detail.tests.running.isEmpty)
    }

    // MARK: Rows and report

    @Test func hangAndStallLinkTheNewestReport() {
        let events = [
            Self.event(1, "admitted"), Self.event(50, "stall", path: "/tmp/stall.txt"),
            Self.event(90, "hang", message: "deadlock", path: "/tmp/hang.txt"), Self.event(91, "timeLimit"),
            Self.event(95, "exit", exit: 124),
        ]
        let detail = Self.detail(phase: .ended, events: events, exit: 124)
        #expect(detail.report == SlotJobDetail.Report(kind: .hang, path: "/tmp/hang.txt", message: "deadlock"))
        #expect(detail.rows.filter(\.isAlert).map(\.text) == ["Stalled", "Hung: deadlock", "Time limit exceeded", "Exited 124"])
    }

    @Test func aReportWithoutAPathIsNoLink() {
        let detail = Self.detail(events: [Self.event(1, "stall")])
        #expect(detail.report == nil)
    }

    @Test func anUnknownKindShowsGenerically() {
        let detail = Self.detail(events: [Self.event(1, "teleported", message: "beam")])
        #expect(detail.rows.map(\.text) == ["teleported: beam"])
        #expect(detail.rows.first?.symbol == "circle")
    }

    @Test func rowIDsAreTheEventsIndices() {
        let events = [Self.event(0, "queued"), Self.event(1, "test", name: "a()", result: "started"), Self.event(2, "admitted")]
        #expect(Self.detail(events: events).rows.map(\.id) == [0, 2])
    }

    // MARK: Status text

    @Test func eachStatusHasItsText() {
        #expect(SlotJobDetail.statusText(.loading) == "Loading…")
        #expect(SlotJobDetail.statusText(.unavailable("gone")) == "No timeline: gone")
        #expect(SlotJobDetail.statusText(.waiting) == "Waiting for a slot")
        #expect(SlotJobDetail.statusText(.running) == "Running")
        #expect(SlotJobDetail.statusText(.exited(0)) == "Succeeded")
        #expect(SlotJobDetail.statusText(.exited(65)) == "Failed · exit 65")
        #expect(SlotJobDetail.statusText(.endedWithoutExit(nil)) == "Ended · no exit recorded")
        #expect(SlotJobDetail.statusText(.endedWithoutExit("Yielded the device")) == "Ended · Yielded the device")
    }

    // MARK: Samples

    static func sample(_ seconds: TimeInterval, cpu: Double, bytes: UInt64) -> SlotTimelineSample {
        SlotTimelineSample(at: at(seconds), cpuPercent: cpu, footprintBytes: bytes, processes: 3)
    }

    @Test func samplesSummariseTheLatestAndThePeak() throws {
        let summary = try #require(SlotSampleSummary(samples: [
            Self.sample(0, cpu: 120, bytes: 4_500_000_000), Self.sample(2, cpu: 233.6, bytes: 3_100_000_000),
        ]))
        #expect(summary.cpu == "234%")
        #expect(summary.memory == "3.1 GB")
        #expect(summary.peakMemory == "4.5 GB")
        #expect(summary.processes == 3)
    }

    @Test func memoryUnderAGigabyteIsInMegabytes() throws {
        let summary = try #require(SlotSampleSummary(samples: [Self.sample(0, cpu: 0, bytes: 512_000_000)]))
        #expect(summary.memory == "512 MB")
        #expect(summary.cpu == "0%")
        #expect(SlotSampleSummary.bytes(0) == "0 MB")
        #expect(SlotSampleSummary.percent(.nan) == "0%")
        #expect(SlotSampleSummary.percent(-5) == "0%")
    }

    @Test func noSamplesNoSummary() {
        #expect(SlotSampleSummary(samples: []) == nil)
    }

    // MARK: Durations

    @Test func durationsFormat() {
        #expect(SlotJobDetail.duration(-3) == "0s")
        #expect(SlotJobDetail.duration(0.6) == "0s")
        #expect(SlotJobDetail.duration(59.9) == "59s")
        #expect(SlotJobDetail.duration(60) == "1m 00s")
        #expect(SlotJobDetail.duration(3_599) == "59m 59s")
        #expect(SlotJobDetail.duration(3_720) == "1h 02m")
        #expect(SlotJobDetail.duration(.infinity) == "0s")
        #expect(SlotJobDetail.duration(.nan) == "0s")
    }
}

@Suite(.timeLimit(.minutes(1))) struct SlotTimelineIDTests {
    @Test func ownIDIsPoolSeqPid() {
        #expect(SlotTimelineID.timelineID(SlotJobDetailTests.meta()) == "xcode-7-4242")
    }

    @Test(arguments: [
        ("xcode-3-99", "xcode:3"), ("my-pool-12-7", "my-pool:12"), ("vm-0-1", "vm:0"),
    ])
    func parsesAValidID(_ id: String, _ job: String) {
        #expect(SlotTimelineID.jobID(timelineID: id) == job)
    }

    @Test(arguments: ["", "xcode", "xcode-3", "-3-99", "xcode-a-99", "xcode-3-b", "xcode--99", "xcode-3-", "xcode-+3-99", "x/y-3-9",
                      String(repeating: "a", count: 300) + "-1-2"])
    func rejectsAMalformedID(_ id: String) {
        #expect(SlotTimelineID.jobID(timelineID: id) == nil)
    }

    @Test func childrenAreTheRunsNamingItAsParent() {
        let runs = [
            SlotTimelineSummary(jobID: "xcode:9", pool: "xcode", parent: "xcode-7-4242", ended: false),
            SlotTimelineSummary(jobID: "xcode:8", pool: "xcode", parent: "xcode-7-1", ended: true),
            SlotTimelineSummary(jobID: "vm:2", pool: "vm", parent: "xcode-7-4242", ended: true),
            SlotTimelineSummary(jobID: "xcode:7", pool: "xcode", ended: false),
        ]
        #expect(SlotTimelineID.children(of: SlotJobDetailTests.meta(), in: runs).map(\.jobID) == ["xcode:9", "vm:2"])
    }
}
