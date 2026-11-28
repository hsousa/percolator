import Foundation
import PercolatorClient
import PercolatorProtocol
import Slots
import Testing
@testable import PercolatorCore

/// `slots.follow` / `slots.unfollow` / `slots.timelines` through a real daemon whose `XCSLOT_HOME` is a temp dir (#706).
@Suite(.serialized, .timeLimit(.minutes(1))) struct SlotTimelineServerTests {
    private struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let daemon: Daemon
        let root: URL

        static func make() async throws -> Rig {
            let temp = try TempDir()
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            let xcslot = paths.xcslotHome
            let path = try StubClaude.path(in: temp.url)
            let home = temp.url.path
            let daemon = try await Daemon(paths: paths, version: "test", environment: {
                ["PATH": path, "HOME": home, "XCSLOT_HOME": xcslot.path]
            })
            try await daemon.start()
            return Rig(temp: temp, paths: paths, daemon: daemon, root: SlotStore.defaultRoot(environment: ["XCSLOT_HOME": xcslot.path]))
        }

        func connect() async throws -> EnvelopeClient { try await EnvelopeClient.connect(to: paths.socket) }

        func writer(seq: UInt64) throws -> TimelineWriter {
            try TimelineStore(root: root).create(meta: TimelineMeta(
                pool: "xcode", seq: seq, pid: 4242, label: "test \(seq)", command: "swift test", project: "snout", worktree: "/w", weight: 1,
                maxRun: nil, maxIdle: nil, startedAt: nil, enqueuedAt: Date(timeIntervalSince1970: 5_000), parent: nil
            ))
        }

        func teardown() async {
            await daemon.stop()
            temp.remove()
        }
    }

    @Test func followAnswersTheSnapshotThenPushesDeltasUntilUnfollowed() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        var writer = try rig.writer(seq: 1)
        defer { writer.close() }
        try writer.append(lines: ["before"])
        var client = try await rig.connect()
        defer { client.connection.cancel() }
        guard case let .slotTimeline(snapshot) = try await client.request(1, .slotsFollow(SlotFollowParams(jobID: "xcode:1"))) else {
            Issue.record("expected slotTimeline"); return
        }
        #expect(snapshot.jobID == "xcode:1")
        #expect(snapshot.followID == 1)
        #expect(snapshot.lines == ["before"])
        #expect(await rig.daemon.slots.timelineFollowCount == 1)
        try writer.append(lines: ["after"])
        let delta = try await client.timelinePush()
        #expect(delta.followID == 1)
        #expect(delta.lines == ["after"])

        #expect(try await client.request(2, .slotsUnfollow(SlotFollowParams(jobID: "xcode:1"))) == .accepted)
        #expect(await rig.daemon.slots.timelineFollowCount == 0, "answered once the follow's watch stopped")
        #expect(try await client.request(3, .slotsUnfollow(SlotFollowParams(jobID: "xcode:1"))) == .accepted, "unknown follow: accepted")
        // Nothing is pushed after the answer.
        try writer.append(lines: ["unfollowed"])
        try await client.send(4, .slotsTimelines)
        while let envelope = try await client.next() {
            if case .event = envelope { continue }
            guard case .response(4, .slotTimelines(let list)) = envelope else { Issue.record("expected no push after unfollow: \(envelope)"); return }
            #expect(list.map(\.jobID) == ["xcode:1"])
            break
        }
    }

    @Test func aSecondFollowOfAJobReplacesTheFirstWithANewFollowID() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        var one = try rig.writer(seq: 1)
        defer { one.close() }
        var two = try rig.writer(seq: 2)
        defer { two.close() }
        var client = try await rig.connect()
        defer { client.connection.cancel() }
        guard case let .slotTimeline(first) = try await client.request(1, .slotsFollow(SlotFollowParams(jobID: "xcode:1"))),
              case let .slotTimeline(other) = try await client.request(2, .slotsFollow(SlotFollowParams(jobID: "xcode:2"))),
              case let .slotTimeline(second) = try await client.request(3, .slotsFollow(SlotFollowParams(jobID: "xcode:1"))) else {
            Issue.record("expected slotTimeline answers"); return
        }
        #expect([first.followID, other.followID, second.followID] == [1, 2, 3])
        #expect(await waitFor { await rig.daemon.slots.timelineFollowCount == 2 }, "the replaced follow's watch stopped; two jobs followed")
        try one.append(lines: ["x"])
        let delta = try await client.timelinePush()
        #expect(delta.jobID == "xcode:1")
        #expect(delta.followID == 3)
    }

    @Test func aClosedConnectionStopsItsFollows() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        var writer = try rig.writer(seq: 1)
        defer { writer.close() }
        var client = try await rig.connect()
        guard case .slotTimeline = try await client.request(1, .slotsFollow(SlotFollowParams(jobID: "xcode:1"))) else {
            Issue.record("expected slotTimeline"); return
        }
        #expect(await rig.daemon.slots.timelineFollowCount == 1)
        client.connection.cancel()
        #expect(await waitFor { await rig.daemon.slots.timelineFollowCount == 0 })
    }

    @Test func refusalsAreTheAnswer() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        var client = try await rig.connect()
        defer { client.connection.cancel() }
        guard case let .failure(missing) = try await client.request(1, .slotsFollow(SlotFollowParams(jobID: "xcode:9"))),
              case let .failure(malformed) = try await client.request(2, .slotsFollow(SlotFollowParams(jobID: "nope"))) else {
            Issue.record("expected failures"); return
        }
        #expect(missing.code == .notFound)
        #expect(malformed.code == .invalidRequest)
        #expect(try await client.request(3, .slotsTimelines) == .slotTimelines([]))
    }

    @Test func liveFollowsPerConnectionAreCappedEndedAndRefusedOnesAreNot() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        let cap = UInt64(DaemonServer.maxTimelineFollows)
        // Ended runs (writer gone) and missing jobs hold nothing, so they don't count.
        var ended = try rig.writer(seq: 100)
        ended.close()
        var writers = try (1...cap + 1).map { try rig.writer(seq: $0) }
        defer { for index in writers.indices { writers[index].close() } }
        var client = try await rig.connect()
        defer { client.connection.cancel() }
        guard case .slotTimeline = try await client.request(1, .slotsFollow(SlotFollowParams(jobID: "xcode:100"))),
              case .failure = try await client.request(2, .slotsFollow(SlotFollowParams(jobID: "xcode:404"))) else {
            Issue.record("expected an ended snapshot and a refusal"); return
        }
        for seq in 1...cap {
            guard case .slotTimeline = try await client.request(10 + seq, .slotsFollow(SlotFollowParams(jobID: "xcode:\(seq)"))) else {
                Issue.record("expected slotTimeline for \(seq)"); return
            }
        }
        guard case let .failure(refusal) = try await client.request(100, .slotsFollow(SlotFollowParams(jobID: "xcode:\(cap + 1)"))) else {
            Issue.record("expected the cap"); return
        }
        #expect(refusal.code == .internalError, "retryable: a client backs off and tries again")
        // Re-following a followed job and following after an unfollow still work.
        guard case .slotTimeline = try await client.request(101, .slotsFollow(SlotFollowParams(jobID: "xcode:1"))) else {
            Issue.record("expected a replacing follow"); return
        }
        #expect(try await client.request(102, .slotsUnfollow(SlotFollowParams(jobID: "xcode:2"))) == .accepted)
        guard case .slotTimeline = try await client.request(103, .slotsFollow(SlotFollowParams(jobID: "xcode:\(cap + 1)"))) else {
            Issue.record("expected a follow after an unfollow"); return
        }
        #expect(await waitFor { await rig.daemon.slots.timelineFollowCount == Int(cap) })
    }

    // MARK: Frame fitting

    @Test func anOversizedSnapshotLosesItsOldestSamplesFirstAndSaysTrimmed() throws {
        let at = Date(timeIntervalSince1970: 1)
        let samples = (0..<200).map { SlotTimelineSample(at: at, cpuPercent: Double($0), footprintBytes: 1, processes: 1) }
        let snapshot = SlotTimelineSnapshot(
            jobID: "a:1", followID: 1, meta: nil, events: [SlotTimelineEvent(at: at, kind: "queued")], samples: samples, lines: ["l"], ended: false
        )
        let envelope = { (value: SlotTimelineSnapshot) in Envelope.response(id: 1, .slotTimeline(value)) }
        let whole = try envelope(snapshot).frame().payload.count
        let frame = try DaemonServer.fittedTimeline(snapshot, limit: whole - 1, as: envelope)
        #expect(frame.payload.count <= whole - 1)
        guard case .response(1, .slotTimeline(let fitted)) = try Envelope(frame: frame) else { Issue.record("expected slotTimeline"); return }
        #expect(fitted.trimmed == true)
        #expect(fitted.samples.count == 199, "only what must go")
        #expect(fitted.samples.last?.cpuPercent == 199, "the newest are kept")
        #expect(fitted.events.count == 1 && fitted.lines == ["l"])
        // Too small for any sample: they all go, then the oldest events.
        let tight = try DaemonServer.fittedTimeline(snapshot, limit: whole / 4, as: envelope)
        guard case .response(1, .slotTimeline(let small)) = try Envelope(frame: tight) else { Issue.record("expected slotTimeline"); return }
        #expect(small.samples.count < 200 && small.trimmed == true)
        #expect(try DaemonServer.fittedTimeline(snapshot, limit: whole, as: envelope).payload.count == whole, "a fitting snapshot is untouched")
    }

    @Test func whenNoSampleCanStayTheyAllGoAndTheOldestEventsFollow() throws {
        let at = Date(timeIntervalSince1970: 1)
        let events = (0..<300).map { SlotTimelineEvent(at: at, kind: "test", name: "test \($0)") }
        let snapshot = SlotTimelineSnapshot(
            jobID: "a:1", followID: 1, meta: nil, events: events, samples: [SlotTimelineSample(at: at, cpuPercent: 1, footprintBytes: 1, processes: 1)],
            lines: [], ended: false
        )
        let envelope = { (value: SlotTimelineSnapshot) in Envelope.response(id: 1, .slotTimeline(value)) }
        let whole = try envelope(snapshot).frame().payload.count
        let frame = try DaemonServer.fittedTimeline(snapshot, limit: whole / 2, as: envelope)
        guard case .response(1, .slotTimeline(let fitted)) = try Envelope(frame: frame) else { Issue.record("expected slotTimeline"); return }
        #expect(fitted.samples.isEmpty)
        #expect(fitted.events.count < 300 && fitted.events.count > 100)
        #expect(fitted.events.last?.name == "test 299")
        #expect(frame.payload.count <= whole / 2)
        // Nothing fits at all: everything cut (the send then fails on its own).
        let hopeless = try DaemonServer.fittedTimeline(snapshot, limit: 10, as: envelope)
        guard case .response(1, .slotTimeline(let empty)) = try Envelope(frame: hopeless) else { Issue.record("expected slotTimeline"); return }
        #expect(empty.events.isEmpty && empty.samples.isEmpty && empty.trimmed == true)
    }

    @Test func anOversizedDeltaLosesItsOldestLinesAndSaysSkipped() throws {
        let delta = SlotTimelineDelta(jobID: "a:1", followID: 1, lines: (0..<100).map { "line \($0)" })
        let whole = try Envelope.slotTimeline(delta).frame().payload.count
        let frame = try DaemonServer.fittedTimeline(delta, limit: whole - 20, as: Envelope.slotTimeline)
        guard case .slotTimeline(let fitted) = try Envelope(frame: frame) else { Issue.record("expected slots.timeline"); return }
        #expect(fitted.skipped == true)
        #expect(fitted.lines.last == "line 99")
        #expect(fitted.lines.count < 100 && fitted.lines.count > 90)
    }
}

extension EnvelopeClient {
    /// The next `slots.timeline` push (events skipped).
    mutating func timelinePush() async throws -> SlotTimelineDelta {
        while let envelope = try await next() {
            if case let .slotTimeline(delta) = envelope { return delta }
            if case .event = envelope { continue }
            throw ClientError.unexpectedResponse
        }
        throw ClientError.unexpectedResponse
    }
}
