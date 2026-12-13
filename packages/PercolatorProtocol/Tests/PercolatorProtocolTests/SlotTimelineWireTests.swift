import Foundation
import Testing
@testable import PercolatorProtocol

/// 99 (#706, ADR 0013): `slots.follow`/`slots.unfollow`/`slots.timelines`, `slotTimeline`/`slotTimelines` answers and the
/// `slots.timeline` envelope.
@Suite(.timeLimit(.minutes(1))) struct SlotTimelineWireTests {
    static let at = Date(timeIntervalSince1970: 1000)

    static let meta = SlotTimelineMeta(
        pool: "xcode", seq: 4, pid: 77, label: "test", command: "swift test", project: "/p", worktree: "/p/wt", weight: 2,
        maxRun: 3600, maxIdle: 600, startedAt: at, enqueuedAt: at, parent: "xcode-3-70"
    )

    static let snapshot = SlotTimelineSnapshot(
        jobID: "xcode:4", followID: 1, meta: meta,
        events: [SlotTimelineEvent(at: at, kind: "test", name: "A/b()", result: "passed")],
        samples: [SlotTimelineSample(at: at, cpuPercent: 150, footprintBytes: 1024, processes: 3)],
        lines: ["one", "two"], ended: true, exit: 0, trimmed: true
    )

    static let delta = SlotTimelineDelta(
        jobID: "xcode:4", followID: 1, events: [SlotTimelineEvent(at: at, kind: "exit", exit: 1, seconds: 2.5)], lines: ["three"],
        skipped: true, ended: true, exit: 1
    )

    static let summary = SlotTimelineSummary(
        jobID: "xcode:4", pool: "xcode", label: "test", command: "swift test", project: "/p", worktree: "/p/wt",
        sessionID: SlotsWireTests.session, parent: "xcode-3-70", enqueuedAt: at, startedAt: at, endedAt: at, ended: true, exit: 0
    )

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(raw.utf8))
    }

    private func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func requestsAreGolden() throws {
        #expect(try json(Envelope.request(id: 1, .slotsFollow(SlotFollowParams(jobID: "xcode:4"))))
            == #"{"id":1,"method":"slots.follow","params":{"jobID":"xcode:4"},"type":"req"}"#)
        #expect(try json(Envelope.request(id: 2, .slotsUnfollow(SlotFollowParams(jobID: "xcode:4"))))
            == #"{"id":2,"method":"slots.unfollow","params":{"jobID":"xcode:4"},"type":"req"}"#)
        #expect(try json(Envelope.request(id: 3, .slotsTimelines)) == #"{"id":3,"method":"slots.timelines","type":"req"}"#)
        for request: Request in [.slotsFollow(SlotFollowParams(jobID: "a:1")), .slotsUnfollow(SlotFollowParams(jobID: "a:1")), .slotsTimelines] {
            #expect(try roundTrip(.request(id: 9, request)) == .request(id: 9, request))
        }
    }

    @Test func snapshotIsGolden() throws {
        let envelope = Envelope.response(id: 1, .slotTimeline(Self.snapshot))
        #expect(try json(envelope) == #"{"id":1,"ok":true,"result":{"kind":"slotTimeline","value":{"ended":true,"events":[{"at":"1970-01-01T00:16:40.000Z","kind":"test","name":"A/b()","result":"passed"}],"exit":0,"followID":1,"jobID":"xcode:4","lines":["one","two"],"meta":{"command":"swift test","enqueuedAt":"1970-01-01T00:16:40.000Z","label":"test","maxIdle":600,"maxRun":3600,"parent":"xcode-3-70","pid":77,"pool":"xcode","project":"/p","seq":4,"startedAt":"1970-01-01T00:16:40.000Z","weight":2,"worktree":"/p/wt"},"samples":[{"at":"1970-01-01T00:16:40.000Z","cpuPercent":150,"footprintBytes":1024,"processes":3}],"trimmed":true}},"type":"res"}"#)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func runningSnapshotOmitsExitAndTrimmed() throws {
        let running = SlotTimelineSnapshot(jobID: "a:1", followID: 2, meta: nil, events: [], samples: [], lines: [], ended: false)
        #expect(try json(running) == #"{"ended":false,"events":[],"followID":2,"jobID":"a:1","lines":[],"samples":[]}"#)
    }

    @Test func deltaEnvelopeIsGolden() throws {
        let envelope = Envelope.slotTimeline(Self.delta)
        #expect(try json(envelope) == #"{"payload":{"ended":true,"events":[{"at":"1970-01-01T00:16:40.000Z","exit":1,"kind":"exit","seconds":2.5}],"exit":1,"followID":1,"jobID":"xcode:4","lines":["three"],"samples":[],"skipped":true},"type":"slots.timeline"}"#)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func timelinesAnswerIsGolden() throws {
        #expect(Self.summary.id == "xcode:4", "identified by its job")
        let envelope = Envelope.response(id: 4, .slotTimelines([Self.summary]))
        #expect(try json(envelope) == #"{"id":4,"ok":true,"result":{"kind":"slotTimelines","value":[{"command":"swift test","ended":true,"endedAt":"1970-01-01T00:16:40.000Z","enqueuedAt":"1970-01-01T00:16:40.000Z","exit":0,"jobID":"xcode:4","label":"test","parent":"xcode-3-70","pool":"xcode","project":"/p","sessionID":"h:s","startedAt":"1970-01-01T00:16:40.000Z","worktree":"/p/wt"}]},"type":"res"}"#)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func anUnknownEventKindAndWrongTypedFieldsDecode() throws {
        let event = try decode(SlotTimelineEvent.self, #"{"at":"1970-01-01T00:16:40Z","kind":"laterKind","exit":"x","suite":3,"message":"m"}"#)
        #expect(event == SlotTimelineEvent(at: Self.at, kind: "laterKind", message: "m"))
    }

    @Test func malformedEntriesAreDroppedNotTheEnvelope() throws {
        let raw = #"{"jobID":"a:1","followID":1,"meta":{"pool":3},"events":[{"kind":"x"},{"at":"1970-01-01T00:16:40Z","kind":"queued"}],"samples":[{"at":"1970-01-01T00:16:40Z","cpuPercent":"high"}],"lines":["a",4,"b"],"ended":"yes","exit":"0"}"#
        let snapshot = try decode(SlotTimelineSnapshot.self, raw)
        #expect(snapshot.meta == nil)
        #expect(snapshot.events == [SlotTimelineEvent(at: Self.at, kind: "queued")])
        #expect(snapshot.samples == [SlotTimelineSample(at: Self.at, cpuPercent: 0, footprintBytes: 0, processes: 0)])
        #expect(snapshot.lines == ["a", "b"])
        #expect(snapshot.ended == false)
        #expect(snapshot.exit == nil)
    }

    @Test func missingListsDecodeEmpty() throws {
        let delta = try decode(SlotTimelineDelta.self, #"{"jobID":"a:1","followID":3}"#)
        #expect(delta == SlotTimelineDelta(jobID: "a:1", followID: 3))
        let summary = try decode(SlotTimelineSummary.self, #"{"jobID":"a:1","sessionID":5}"#)
        #expect(summary == SlotTimelineSummary(jobID: "a:1", pool: "", ended: false))
    }

    @Test func idsAreRequired() {
        #expect(throws: (any Error).self) { try decode(SlotTimelineDelta.self, #"{"jobID":"a:1"}"#) }
        #expect(throws: (any Error).self) { try decode(SlotTimelineSnapshot.self, #"{"followID":1}"#) }
        #expect(throws: (any Error).self) { try decode(SlotTimelineSummary.self, #"{"pool":"x"}"#) }
    }

    static let fieldSurfaces: [Int: [String: [String]]] = [
        99: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        100: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        101: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        102: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        103: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        104: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        105: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        106: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        107: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        108: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        109: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        110: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        111: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        112: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        113: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        114: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        115: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        116: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        117: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        118: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        119: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        120: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        121: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        122: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        123: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        124: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        125: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        126: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        127: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        128: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        129: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        130: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        131: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        132: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        133: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        134: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        135: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        136: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        137: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        138: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        139: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        140: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        141: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        142: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        143: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        144: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        145: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        146: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        147: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        148: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        149: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        150: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        151: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        152: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        153: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        154: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        155: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        156: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        157: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        158: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        159: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        160: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        161: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        162: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        163: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        164: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        165: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        166: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        167: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        168: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        169: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        170: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        171: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        172: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        173: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        174: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        175: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        176: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        177: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        178: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        179: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        180: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        181: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        182: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        183: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        184: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        185: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        186: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        187: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        188: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        189: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        190: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        191: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        192: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        193: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        194: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        195: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        196: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        197: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
    ]

    private func keys(_ value: some Encodable) throws -> [String] {
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any]
        return object?.keys.sorted() ?? []
    }

    @Test func fieldKeysArePinned() throws {
        let pinned = try #require(Self.fieldSurfaces[ProtocolVersion.current])
        let event = SlotTimelineEvent(
            at: Self.at, kind: "k", message: "m", output: "captured", name: "n", result: "r", suite: true, path: "/x", exit: 1, seconds: 1
        )
        #expect(try keys(SlotFollowParams(jobID: "a:1")) == pinned["SlotFollowParams"])
        #expect(try keys(Self.meta) == pinned["SlotTimelineMeta"])
        #expect(try keys(event) == pinned["SlotTimelineEvent"])
        #expect(try keys(Self.snapshot.samples[0]) == pinned["SlotTimelineSample"])
        #expect(try keys(Self.snapshot) == pinned["SlotTimelineSnapshot"])
        #expect(try keys(Self.delta) == pinned["SlotTimelineDelta"])
        #expect(try keys(Self.summary) == pinned["SlotTimelineSummary"])
    }
}
