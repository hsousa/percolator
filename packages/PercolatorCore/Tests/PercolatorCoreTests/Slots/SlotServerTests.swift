import Darwin
import Foundation
import PercolatorClient
import PercolatorProtocol
import Slots
import Testing
@testable import PercolatorCore

/// `slots.*` through a real daemon whose `XCSLOT_HOME` is a temp dir, with pid liveness (tickets written by the test).
@Suite(.serialized, .timeLimit(.minutes(1))) struct SlotServerTests {
    private struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let daemon: Daemon
        let store: SlotStore
        let projectPath: String

        static func make() async throws -> Rig {
            let temp = try TempDir()
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            let project = temp.url.appending(path: "snout", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let xcslot = temp.url.appending(path: "xcslot", directoryHint: .isDirectory)
            let path = try StubClaude.path(in: temp.url)
            let home = temp.url.path
            let daemon = try await Daemon(paths: paths, version: "test", environment: {
                ["PATH": path, "HOME": home, "XCSLOT_HOME": xcslot.path, "PERCOLATOR_SLOTS_PID_LIVENESS": "1"]
            })
            try await daemon.start()
            let store = SlotStore(root: SlotStore.defaultRoot(environment: ["XCSLOT_HOME": xcslot.path]), liveness: .pidAlive)
            return Rig(temp: temp, paths: paths, daemon: daemon, store: store, projectPath: project.path)
        }

        func connect() async throws -> EnvelopeClient {
            try await EnvelopeClient.connect(to: paths.socket)
        }

        func session(_ client: inout EnvelopeClient) async throws -> Session {
            guard case let .project(project) = try await client.request(1_000, .projectAdd(ProjectAddParams(path: projectPath))),
                  case let .sessionCreated(created) = try await client.request(
                    1_001, .sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))
                  ) else {
                throw ClientError.unexpectedResponse
            }
            return created.session
        }

        func enqueue(label: String = "build") throws -> HeldTicket {
            try store.enqueue(pool: "xcode", weight: 1, identity: WorkspaceIdentity(project: "snout", worktree: projectPath), label: label, command: ["xcodebuild"])
        }

        func teardown() async {
            await daemon.stop()
            temp.remove()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribeAnswersWithTheSnapshotThenPushesChangesUntilUnsubscribed() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        var client = try await rig.connect()
        defer { client.connection.cancel() }
        let session = try await rig.session(&client)
        guard case let .project(project) = try await client.request(9, .projectAdd(ProjectAddParams(path: rig.projectPath))),
              let home = project.homeSessionID else { Issue.record("expected the project's home session"); return }
        #expect(home != session.id)

        guard case let .slotSnapshot(initial) = try await client.request(1, .slotsSubscribe) else { Issue.record("expected slotSnapshot"); return }
        #expect(initial.jobs.isEmpty)
        #expect(await rig.daemon.slots.subscriberCount() == 1)
        let held = try rig.enqueue()
        defer { held.release() }
        let pushed = try await client.slotsPush()
        // Two root sessions of one project: the home session wins.
        #expect(pushed.jobs.map(\.sessionID) == [home])
        #expect(pushed.revision > initial.revision)

        #expect(try await client.request(2, .slotsUnsubscribe) == .accepted)
        #expect(await slotEventually { await rig.daemon.slots.subscriberCount() == 0 })
        // A second unsubscribe is answered too.
        #expect(try await client.request(3, .slotsUnsubscribe) == .accepted)
        #expect(await rig.daemon.slots.subscriberCount() == 0)
        // Nothing is pushed after the answer.
        held.release()
        try await Task.sleep(for: .milliseconds(300))
        try await client.send(4, .projectAdd(ProjectAddParams(path: rig.projectPath)))
        while let envelope = try await client.next() {
            if case .event = envelope { continue }
            guard case .response(4, .project) = envelope else { Issue.record("expected no push after unsubscribing: \(envelope)"); return }
            break
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aClosedConnectionLetsGoOfItsSubscriptionEvenMidPush() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        var client = try await rig.connect()
        guard case .slotSnapshot = try await client.request(1, .slotsSubscribe) else { Issue.record("expected slotSnapshot"); return }
        var other = try await rig.connect()
        defer { other.connection.cancel() }
        guard case .slotSnapshot = try await other.request(1, .slotsSubscribe) else { Issue.record("expected slotSnapshot"); return }
        #expect(await rig.daemon.slots.subscriberCount() == 2)

        // Gone while a change is on its way to it.
        let held = try rig.enqueue()
        defer { held.release() }
        client.connection.cancel()
        #expect(await slotEventually { await rig.daemon.slots.subscriberCount() == 1 })
        // The other connection still gets pushes.
        #expect(try await other.slotsPush().jobs.count == 1)
        other.connection.cancel()
        #expect(await slotEventually { await rig.daemon.slots.subscriberCount() == 0 })
        #expect(await !rig.daemon.slots.isWatching)
    }

    @Test(.timeLimit(.minutes(1)))
    func prioritizeRoundTrips() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        var client = try await rig.connect()
        defer { client.connection.cancel() }
        let session = try await rig.session(&client)

        #expect(try await client.request(1, .slotsPrioritize(SlotPrioritizeParams(sessionID: session.id, minutes: 10))) == .accepted)
        #expect(try rig.store.snapshot().pools.first?.priority?.worktree == rig.projectPath)
        let unknown = SlotPrioritizeParams(sessionID: SessionID(host: session.id.host, local: "nope"))
        guard case let .failure(error) = try await client.request(2, .slotsPrioritize(unknown)) else { Issue.record("expected failure"); return }
        #expect(error.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelSendsSIGTERMToTheJobsProcess() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        var client = try await rig.connect()
        defer { client.connection.cancel() }
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        try sleeper.run()
        defer { if sleeper.isRunning { sleeper.terminate() } }
        let tickets = rig.store.root.appending(path: "pools/xcode/tickets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tickets, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: tickets.deletingLastPathComponent().appending(path: ".lock").path, contents: nil)  // like enqueue
        let ticket = #"{"seq":7,"pid":\#(sleeper.processIdentifier),"pool":"xcode","worktree":"\#(rig.projectPath)","label":"tests"}"#
        try Data(ticket.utf8).write(to: tickets.appending(path: "7-\(sleeper.processIdentifier).json"))

        try #require(try await client.request(1, .slotsCancel(SlotCancelParams(jobID: "xcode:7"))) == .accepted)
        // Bounded and async (never `waitUntilExit()`: it blocks a cooperative thread the in-process daemon needs, and a
        // time limit can't interrupt it).
        try #require(await slotExited(sleeper), "the cancelled job's process is still running")
        #expect(sleeper.terminationReason == .uncaughtSignal && sleeper.terminationStatus == SIGTERM)
        guard case let .failure(gone) = try await client.request(2, .slotsCancel(SlotCancelParams(jobID: "xcode:7"))) else {
            Issue.record("expected failure"); return
        }
        #expect(gone.code == .notFound)
        guard case let .failure(malformed) = try await client.request(3, .slotsCancel(SlotCancelParams(jobID: "seven"))) else {
            Issue.record("expected failure"); return
        }
        #expect(malformed.code == .invalidRequest)
    }

    private static func job(_ seq: Int, _ state: SlotJobState, label: String) -> SlotJob {
        SlotJob(
            id: "xcode:\(seq)", pool: "xcode", weight: 1, state: state, position: state == .waiting ? seq : nil, project: "snout",
            worktree: "/w/\(seq)", label: label, command: "c", enqueuedAt: Date(timeIntervalSince1970: 0)
        )
    }

    /// The snapshot a fitted frame carries, whichever envelope it is.
    private static func carried(_ frame: Frame) throws -> SlotSnapshot? {
        switch try Envelope(frame: frame) {
        case .slots(let snapshot), .response(_, .slotSnapshot(let snapshot)): snapshot
        default: nil
        }
    }

    /// Big labels keep the job count (and each encode) small; the boundary is found per envelope kind, then a queue of
    /// exactly that many waiting jobs must go out whole and one more must lose exactly one.
    @Test(arguments: ["push", "answer"])
    func aSnapshotTooBigForAFrameDropsOnlyTheWaitingJobsThatDontFit(kind: String) throws {
        let envelope: (SlotSnapshot) -> Envelope
        if kind == "push" {
            envelope = { Envelope.slots($0) }
        } else {
            envelope = { Envelope.response(id: UInt64.max, Response.slotSnapshot($0)) }
        }
        let label = String(repeating: "l", count: 8_000)
        let jobs = [Self.job(0, .running, label: label)] + (1...2_500).map { Self.job($0, .waiting, label: label) }
        let pools = [SlotPool(name: "xcode", budget: 1, used: 1)]
        let big = SlotSnapshot(revision: 3, pools: pools, jobs: jobs)
        #expect(!FrameCodec.fits(try envelope(big).frame()))
        let frame = try DaemonServer.fitted(big, as: envelope)
        #expect(FrameCodec.fits(frame))
        let fitted = try #require(try Self.carried(frame))
        #expect(fitted.jobs.count > 1 && fitted.jobs.count < jobs.count)
        #expect(fitted.jobs == Array(jobs.prefix(fitted.jobs.count)))
        #expect(fitted.pools == pools && fitted.revision == 3)

        let exact = SlotSnapshot(revision: 3, pools: pools, jobs: fitted.jobs)
        #expect(try Self.carried(DaemonServer.fitted(exact, as: envelope)) == exact)
        let oneOver = SlotSnapshot(revision: 3, pools: pools, jobs: Array(jobs.prefix(fitted.jobs.count + 1)))
        #expect(!FrameCodec.fits(try envelope(oneOver).frame()))
        #expect(try Self.carried(DaemonServer.fitted(oneOver, as: envelope))?.jobs == fitted.jobs)
    }

    @Test func runningJobsAreCutOnlyWhenNoWaitingJobFits() throws {
        let label = String(repeating: "r", count: 8_000)
        let jobs = (1...2_500).map { Self.job($0, .running, label: label) } + [Self.job(9_999, .waiting, label: label)]
        let big = SlotSnapshot(revision: 1, pools: [], jobs: jobs)
        let fitted = try #require(try Self.carried(DaemonServer.fitted(big, as: Envelope.slots)))
        #expect(fitted.jobs.allSatisfy { $0.state == .running })
        #expect(fitted.jobs == Array(jobs.prefix(fitted.jobs.count)) && !fitted.jobs.isEmpty)
        let small = SlotSnapshot(revision: 1, pools: [], jobs: Array(jobs.prefix(3)))
        #expect(try Self.carried(DaemonServer.fitted(small, as: Envelope.slots)) == small)
    }
}

extension EnvelopeClient {
    /// Sends `request` and returns its response, skipping events.
    mutating func request(_ id: UInt64, _ request: Request) async throws -> Response {
        try await send(id, request)
        while let envelope = try await next() {
            if case let .response(answered, response) = envelope, answered == id { return response }
        }
        throw ClientError.unexpectedResponse
    }

    /// The next pushed `slots` envelope, skipping events.
    mutating func slotsPush() async throws -> SlotSnapshot {
        while let envelope = try await next() {
            if case let .slots(snapshot) = envelope { return snapshot }
            if case .event = envelope { continue }
            throw ClientError.unexpectedResponse
        }
        throw ClientError.unexpectedResponse
    }
}
