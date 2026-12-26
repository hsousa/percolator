import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SlotsWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    static let snapshot = SlotSnapshot(
        revision: 7,
        pools: [SlotPool(name: "build", budget: 2, used: 1)],
        jobs: [
            SlotJob(
                id: "build:1", pool: "build", weight: 1, state: .running, project: "snout", worktree: "snt-2",
                sessionID: session, label: "UI tests", command: "xcodebuild test",
                enqueuedAt: Date(timeIntervalSince1970: 1000), admittedAt: Date(timeIntervalSince1970: 1010)
            ),
            SlotJob(
                id: "build:2", pool: "build", weight: 2, state: .waiting, position: 1, project: "snout", worktree: "snt-3",
                label: "build", command: "swift build", enqueuedAt: Date(timeIntervalSince1970: 1020)
            ),
        ]
    )

    private func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func requestsRoundTrip() throws {
        let requests: [Request] = [
            .slotsSubscribe, .slotsUnsubscribe,
            .slotsPrioritize(SlotPrioritizeParams(sessionID: Self.session, minutes: 10)),
            .slotsPrioritize(SlotPrioritizeParams(sessionID: Self.session)),
            .slotsCancel(SlotCancelParams(jobID: "build:2")),
            .slotsSimulatorShutdown(SlotSimulatorParams(udid: "U-1")),
        ]
        for request in requests {
            #expect(try roundTrip(.request(id: 1, request)) == .request(id: 1, request))
        }
        #expect(Request.slotsSubscribe.method == "slots.subscribe")
        #expect(Request.slotsUnsubscribe.method == "slots.unsubscribe")
        #expect(Request.slotsPrioritize(SlotPrioritizeParams(sessionID: Self.session)).method == "slots.prioritize")
        #expect(Request.slotsCancel(SlotCancelParams(jobID: "x")).method == "slots.cancel")
    }

    @Test func responseRoundTrips() throws {
        let envelope = Envelope.response(id: 2, .slotSnapshot(Self.snapshot))
        #expect(try roundTrip(envelope) == envelope)
        let json = try String(decoding: PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json.contains("\"slotSnapshot\""))
    }

    @Test func envelopeRoundTripsWithType() throws {
        let envelope = Envelope.slots(Self.snapshot)
        #expect(try roundTrip(envelope) == envelope)
        let json = try String(decoding: PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json.contains("\"type\":\"slots\""))
    }

    @Test func jobDecodesWithoutOptionalKeys() throws {
        let json = #"""
        {"id":"build:3","pool":"build","weight":1,"state":"waiting","project":"p","worktree":"w","label":"l","command":"c","enqueuedAt":"2026-11-02T10:00:00Z"}
        """#
        let job = try PercolatorJSON.decoder().decode(SlotJob.self, from: Data(json.utf8))
        #expect(job.position == nil)
        #expect(job.sessionID == nil)
        #expect(job.admittedAt == nil)
    }

    // MARK: - Memory gate hold (104, #696)

    @Test func memoryWaitGoldenAndTolerantDecode() throws {
        var job = Self.snapshot.jobs[1]
        job.memoryWait = .critical
        let json = try String(decoding: PercolatorJSON.encoder().encode(job), as: UTF8.self)
        #expect(json.contains(#""memoryWait":"critical""#))
        #expect(try PercolatorJSON.decoder().decode(SlotJob.self, from: Data(json.utf8)) == job)
        let plain = try String(decoding: PercolatorJSON.encoder().encode(Self.snapshot.jobs[1]), as: UTF8.self)
        #expect(!plain.contains("memoryWait"))
        let base = #"{"id":"xcode:3","pool":"xcode","weight":1,"state":"waiting","project":"p","worktree":"w","label":"l","command":"c","enqueuedAt":"2026-11-02T10:00:00Z""#
        let decode = { (field: String) in try PercolatorJSON.decoder().decode(SlotJob.self, from: Data((base + field + "}").utf8)).memoryWait }
        #expect(try decode("") == nil)
        #expect(try decode(#","memoryWait":"warn""#) == .warn)
        #expect(try decode(#","memoryWait":"critical""#) == .critical)
        #expect(try decode(#","memoryWait":"dire""#) == .warn, "unknown level: still held")
        #expect(try decode(#","memoryWait":4"#) == nil, "wrong type")
    }

    // MARK: - Build folder hold (105, #815)

    @Test func folderWaitGoldenAndTolerantDecode() throws {
        var job = Self.snapshot.jobs[1]
        job.folderWait = SlotFolderWait(folder: "/dd/Percolator-abc", holderID: "xcode:2")
        let json = try String(decoding: PercolatorJSON.encoder().encode(job), as: UTF8.self)
        #expect(json.contains(#""folderWait":{"folder":"/dd/Percolator-abc","holderID":"xcode:2"}"#))
        #expect(try PercolatorJSON.decoder().decode(SlotJob.self, from: Data(json.utf8)) == job)
        let plain = try String(decoding: PercolatorJSON.encoder().encode(Self.snapshot.jobs[1]), as: UTF8.self)
        #expect(!plain.contains("folderWait"))
        let base = #"{"id":"xcode:3","pool":"xcode","weight":1,"state":"waiting","project":"p","worktree":"w","label":"l","command":"c","enqueuedAt":"2026-11-02T10:00:00Z""#
        let decode = { (field: String) in try PercolatorJSON.decoder().decode(SlotJob.self, from: Data((base + field + "}").utf8)).folderWait }
        #expect(try decode("") == nil)
        #expect(try decode(#","folderWait":{"folder":"/f","holderID":"xcode:1"}"#) == SlotFolderWait(folder: "/f", holderID: "xcode:1"))
        #expect(try decode(#","folderWait":{"folder":"/f"}"#) == nil, "holder required")
        #expect(try decode(#","folderWait":"/f""#) == nil, "wrong type")
    }

    // MARK: - Tool call (156, #1101)

    @Test func toolUseIDGoldenAndTolerantDecode() throws {
        var job = Self.snapshot.jobs[0]
        job.toolUseID = "toolu_01"
        let json = try String(decoding: PercolatorJSON.encoder().encode(job), as: UTF8.self)
        #expect(json.contains(#""toolUseID":"toolu_01""#))
        #expect(try PercolatorJSON.decoder().decode(SlotJob.self, from: Data(json.utf8)) == job)
        let plain = try String(decoding: PercolatorJSON.encoder().encode(Self.snapshot.jobs[0]), as: UTF8.self)
        #expect(!plain.contains("toolUseID"))
        let base = #"{"id":"xcode:3","pool":"xcode","weight":1,"state":"running","project":"p","worktree":"w","label":"l","command":"c","enqueuedAt":"2026-11-02T10:00:00Z""#
        let decode = { (field: String) in try PercolatorJSON.decoder().decode(SlotJob.self, from: Data((base + field + "}").utf8)).toolUseID }
        #expect(try decode("") == nil, "an older daemon's job")
        #expect(try decode(#","toolUseID":"toolu_9""#) == "toolu_9")
        #expect(try decode(#","toolUseID":"""#) == nil, "empty")
        #expect(try decode(#","toolUseID":7"#) == nil, "wrong type")
    }

    // MARK: - Outside every agent (157, #1110)

    @Test func outsideAgentsGoldenAndTolerantDecode() throws {
        var job = Self.snapshot.jobs[0]
        job.outsideAgents = true
        let json = try String(decoding: PercolatorJSON.encoder().encode(job), as: UTF8.self)
        #expect(json.contains(#""outsideAgents":true"#))
        #expect(try PercolatorJSON.decoder().decode(SlotJob.self, from: Data(json.utf8)) == job)
        let plain = try String(decoding: PercolatorJSON.encoder().encode(Self.snapshot.jobs[0]), as: UTF8.self)
        #expect(!plain.contains("outsideAgents"))
        let built = SlotJob(
            id: "x:1", pool: "x", weight: 1, state: .running, project: "p", worktree: "w", label: "l", command: "c",
            enqueuedAt: Date(timeIntervalSince1970: 0), outsideAgents: false
        )
        #expect(built.outsideAgents == nil, "only true is kept")
        let base = #"{"id":"xcode:3","pool":"xcode","weight":1,"state":"running","project":"p","worktree":"w","label":"l","command":"c","enqueuedAt":"2026-11-02T10:00:00Z""#
        let decode = { (field: String) in try PercolatorJSON.decoder().decode(SlotJob.self, from: Data((base + field + "}").utf8)).outsideAgents }
        #expect(try decode("") == nil, "an older daemon's job")
        #expect(try decode(#","outsideAgents":true"#) == true)
        #expect(try decode(#","outsideAgents":false"#) == nil, "only true kept")
        #expect(try decode(#","outsideAgents":"yes""#) == nil, "wrong type")
    }

    // MARK: - The merge queue's jobs (240, #1609)

    @Test func mergeQueueGoldenAndTolerantDecode() throws {
        let host = HostID(rawValue: "h")
        let project = ProjectID(host: host, local: "p")
        var job = Self.snapshot.jobs[0]
        job.mergeQueue = SlotMergeQueueCheck(projectID: project, sessionID: SessionID(host: host, local: "s"))
        let json = try String(decoding: PercolatorJSON.encoder().encode(job), as: UTF8.self)
        #expect(json.contains(#""mergeQueue":{"projectID":"h:p","sessionID":"h:s"}"#))
        #expect(try PercolatorJSON.decoder().decode(SlotJob.self, from: Data(json.utf8)) == job)
        let plain = try String(decoding: PercolatorJSON.encoder().encode(Self.snapshot.jobs[0]), as: UTF8.self)
        #expect(!plain.contains("mergeQueue"))
        let base = #"{"id":"xcode:3","pool":"xcode","weight":1,"state":"running","project":"p","worktree":"w","label":"l","command":"c","enqueuedAt":"2026-11-02T10:00:00Z""#
        let decode = { (field: String) in try PercolatorJSON.decoder().decode(SlotJob.self, from: Data((base + field + "}").utf8)).mergeQueue }
        #expect(try decode("") == nil, "an older daemon's job")
        #expect(try decode(#","mergeQueue":{"projectID":"h:p"}"#) == SlotMergeQueueCheck(projectID: project), "the target alone")
        #expect(try decode(#","mergeQueue":{"projectID":"h:p","sessionID":7}"#) == SlotMergeQueueCheck(projectID: project))
        #expect(try decode(#","mergeQueue":{"sessionID":"h:s"}"#) == nil, "project required")
        #expect(try decode(#","mergeQueue":true"#) == nil, "wrong type")
    }

    /// 179 (#1299): optional, tolerant.
    @Test func poolCoresPerBuild() throws {
        func decode(_ extra: String) throws -> SlotPool {
            try PercolatorJSON.decoder().decode(SlotPool.self, from: Data(#"{"name":"xcode","budget":3,"used":1\#(extra)}"#.utf8))
        }
        #expect(try decode("") == SlotPool(name: "xcode", budget: 3, used: 1), "an older daemon's pool")
        #expect(try decode(#","coresPerBuild":"12","cores":18"#) == SlotPool(name: "xcode", budget: 3, used: 1, coresPerBuild: "12", cores: 18))
        #expect(try decode(#","coresPerBuild":12,"cores":"many""#) == SlotPool(name: "xcode", budget: 3, used: 1), "wrong types")
        #expect(HostSettingKey.xcslotCoresPerBuild == "xcslot.coresPerBuild")
    }

    /// 181 (#1305): optional, tolerant.
    @Test(arguments: [(#","simulatorCap":4"#, 4 as Int?), ("", nil), (#","simulatorCap":"4""#, nil), (#","simulatorCap":null"#, nil)])
    func snapshotSimulatorCap(_ extra: String, _ expected: Int?) throws {
        let json = #"{"revision":1,"pools":[],"jobs":[]\#(extra)}"#
        #expect(try PercolatorJSON.decoder().decode(SlotSnapshot.self, from: Data(json.utf8)).simulatorCap == expected)
    }

    @Test func snapshotSimulatorCapRoundTripsAndIsOmittedWhenNil() throws {
        let capped = SlotSnapshot(revision: 1, pools: [], jobs: [], simulatorCap: 3)
        #expect(try roundTrip(.slots(capped)) == .slots(capped))
        let text = String(decoding: try PercolatorJSON.encoder().encode(capped), as: UTF8.self)
        #expect(text.contains(#""simulatorCap":3"#))
        let plain = String(decoding: try PercolatorJSON.encoder().encode(SlotSnapshot(revision: 1, pools: [], jobs: [])), as: UTF8.self)
        #expect(!plain.contains("simulatorCap"))
    }

    @Test func simulatorShutdownRequestGolden() throws {
        let request = Request.slotsSimulatorShutdown(SlotSimulatorParams(udid: "U-1"))
        #expect(request.method == "slots.simulatorShutdown")
        let text = String(decoding: try PercolatorJSON.encoder().encode(Envelope.request(id: 7, request)), as: UTF8.self)
        #expect(text == #"{"id":7,"method":"slots.simulatorShutdown","params":{"udid":"U-1"},"type":"req"}"#)
        #expect(!ProtocolFeature.isSupported(method: "slots.simulatorShutdown", byPeer: 180))
        #expect(ProtocolFeature.isSupported(method: "slots.simulatorShutdown", byPeer: 181))
    }

    @Test func unknownStateDecodesAsWaiting() throws {
        #expect(try PercolatorJSON.decoder().decode(SlotJobState.self, from: Data(#""paused""#.utf8)) == .waiting)
        #expect(try PercolatorJSON.decoder().decode(SlotJobState.self, from: Data(#""running""#.utf8)) == .running)
    }

    @Test func sessionIDUsesQualifiedWireString() throws {
        let data = try PercolatorJSON.encoder().encode(SlotPrioritizeParams(sessionID: Self.session, minutes: 5))
        #expect(String(decoding: data, as: UTF8.self).contains("\"h:s\""))
    }

    /// JSON keys of the slots structs with every field set; pinned from version 46.
    static let slotFieldSurfaces: [Int: [String: [String]]] = [
        46: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        47: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        48: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        49: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        50: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        51: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        52: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        53: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        54: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        55: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        56: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        57: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        58: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        59: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        60: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        61: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        62: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        63: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        64: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        65: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        66: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        67: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        68: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        69: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        70: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        71: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        72: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        73: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        74: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        75: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        76: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        77: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        78: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        79: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        80: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        81: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        82: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        83: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        84: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        85: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        86: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        87: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        88: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        89: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        90: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        91: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        92: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        93: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        94: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        95: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        96: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        97: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        98: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        99: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        100: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        101: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        102: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        103: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": ["admittedAt", "command", "enqueuedAt", "id", "label", "pool", "position", "project", "sessionID", "state", "weight", "worktree"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        104: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "id", "label", "memoryWait", "pool", "position", "project", "sessionID", "state", "weight",
                "worktree",
            ],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        105: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        106: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        107: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        108: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        109: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        110: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        111: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        112: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        113: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        114: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        115: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        116: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        117: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        118: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        119: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        120: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        121: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        122: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        123: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        124: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        125: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        126: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        127: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        128: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        129: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        130: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        131: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        132: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        133: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        134: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        135: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        136: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        137: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        138: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        139: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        140: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        141: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        142: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        143: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        144: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        145: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        146: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        147: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        148: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        149: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        150: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        151: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        152: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        153: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        154: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        155: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        156: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "pool", "position", "project", "sessionID",
                "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        157: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        158: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        159: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        160: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        161: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        162: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        163: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        164: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        165: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        166: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        167: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        168: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        169: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        170: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        171: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        172: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        173: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        174: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        175: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        176: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        177: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        178: [
            "SlotPool": ["budget", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        179: [
            "SlotPool": ["budget", "cores", "coresPerBuild", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        180: [
            "SlotPool": ["budget", "cores", "coresPerBuild", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision", "simulators"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        181: [
            "SlotPool": ["budget", "cores", "coresPerBuild", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision", "simulatorCap", "simulators"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        182: [
            "SlotPool": ["budget", "cores", "coresPerBuild", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision", "simulatorCap", "simulators"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
        183: [
            "SlotPool": ["budget", "cores", "coresPerBuild", "name", "used"],
            "SlotJob": [
                "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
                "project", "sessionID", "state", "toolUseID", "weight", "worktree",
            ],
            "SlotFolderWait": ["folder", "holderID"],
            "SlotSnapshot": ["jobs", "pools", "revision", "simulatorCap", "simulators"],
            "SlotPrioritizeParams": ["minutes", "sessionID"],
            "SlotCancelParams": ["jobID"],
        ],
    ].merging(Dictionary(uniqueKeysWithValues: (184...239).map { ($0, SlotsWireTests.fields184) })) { $1 }
        .merging([240: SlotsWireTests.fields240, 241: SlotsWireTests.fields240, 242: SlotsWireTests.fields240]) { $1 }

    private func keys(_ value: some Encodable) throws -> [String] {
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any]
        return object?.keys.sorted() ?? []
    }

    @Test func fieldKeysArePinned() throws {
        let pinned = try #require(Self.slotFieldSurfaces[ProtocolVersion.current])
        var job = Self.snapshot.jobs[0]
        job.position = 1
        job.memoryWait = .warn
        job.folderWait = SlotFolderWait(folder: "/dd/P-x", holderID: "xcode:1")
        job.toolUseID = "toolu_01"
        job.outsideAgents = true
        let check = SlotMergeQueueCheck(projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"))
        job.mergeQueue = check
        #expect(try keys(check) == pinned["SlotMergeQueueCheck"])
        #expect(try keys(SlotPool(name: "xcode", budget: 3, used: 0, coresPerBuild: "fair", cores: 18)) == pinned["SlotPool"])
        #expect(try keys(SlotFolderWait(folder: "/f", holderID: "xcode:1")) == pinned["SlotFolderWait"])
        #expect(try keys(job) == pinned["SlotJob"])
        var snapshot = Self.snapshot
        snapshot.simulators = []
        snapshot.simulatorCap = 4
        #expect(try keys(snapshot) == pinned["SlotSnapshot"])
        #expect(try keys(SlotPrioritizeParams(sessionID: Self.session, minutes: 5)) == pinned["SlotPrioritizeParams"])
        #expect(try keys(SlotCancelParams(jobID: "x")) == pinned["SlotCancelParams"])
    }

    @Test func emptySnapshot() {
        #expect(SlotSnapshot.empty.revision == 0)
        #expect(SlotSnapshot.empty.pools.isEmpty)
        #expect(SlotSnapshot.empty.jobs.isEmpty)
    }
}

/// 184's slot field pins, unchanged since (kept out of the struct body: length limit).
extension SlotsWireTests {
    /// 240 (#1609): 184's plus the merge queue's mark.
    static let fields240: [String: [String]] = fields184.merging([
        "SlotJob": [
            "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "mergeQueue", "outsideAgents", "pool",
            "position", "project", "sessionID", "state", "toolUseID", "weight", "worktree",
        ],
        "SlotMergeQueueCheck": ["projectID", "sessionID"],
    ]) { $1 }

    static let fields184: [String: [String]] = [
        "SlotPool": ["budget", "cores", "coresPerBuild", "name", "used"],
        "SlotJob": [
            "admittedAt", "command", "enqueuedAt", "folderWait", "id", "label", "memoryWait", "outsideAgents", "pool", "position",
            "project", "sessionID", "state", "toolUseID", "weight", "worktree",
        ],
        "SlotFolderWait": ["folder", "holderID"],
        "SlotSnapshot": ["jobs", "pools", "revision", "simulatorCap", "simulators"],
        "SlotPrioritizeParams": ["minutes", "sessionID"],
        "SlotCancelParams": ["jobID"],
    ]
}
