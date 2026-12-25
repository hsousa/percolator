import Foundation
import PercolatorProtocol
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

/// Records every request and answers with scripted documents.
final class FakeSlotQueueControl: SlotQueueControl {
    private let state: Mutex<(requests: [SlotQueueRequest], answers: [String: String?])>

    /// - Parameter answers: by the request's verb (`status`, `prioritize`, `cancel`, `budget`); a verb without one gets a success
    ///   document, an explicit nil is "couldn't be run".
    init(_ answers: [String: String?] = [:]) { state = Mutex(([], answers)) }

    var requests: [SlotQueueRequest] { state.withLock { $0.requests } }
    /// The requests other than status reads.
    var actions: [SlotQueueRequest] { requests.filter { $0 != .status } }

    func answer(_ verb: String, with text: String?) { state.withLock { _ = $0.answers.updateValue(text, forKey: verb) } }

    func run(_ request: SlotQueueRequest, environment: [String: String]) async -> Data? {
        let verb = request.arguments[0]
        let scripted: String?? = state.withLock {
            $0.requests.append(request)
            return $0.answers[verb]
        }
        let text: String? = switch scripted {
        case .some(let answer): answer
        case nil:
            switch request {
            case .status: #"{"api":1,"kind":"status","pools":[]}"#
            case .prioritize(let worktree, _, _): #"{"api":1,"kind":"prioritized","until":"2026-01-01T00:00:00Z","worktree":"\#(worktree)"}"#
            case .cancel(let id): #"{"api":1,"kind":"cancelled","id":"\#(id)"}"#
            case .budget(let pool, let budget): #"{"api":1,"kind":"budget","pool":"\#(pool)","budget":\#(budget)}"#
            case .cores(let value): #"{"api":1,"kind":"cores","value":"\#(value)"}"#
            case .timelines: #"{"api":1,"kind":"timelines","timelines":[]}"#
            }
        }
        return text.map { Data($0.utf8) }
    }
}

/// `slots.prioritize`, `slots.cancel`, pool budgets and the queue reads over `xcslot`'s JSON API (#1058, #1078).
@Suite(.serialized, .timeLimit(.minutes(1))) struct SlotQueueControlTests {
    private static func status(_ worktrees: [(String, running: Bool)], pool: String = "xcode") -> String {
        func jobs(_ running: Bool) -> String {
            worktrees.enumerated().filter { $0.element.running == running }
                .map { #"{"seq":\#($0.offset + 1),"pid":2,"pool":"\#(pool)","worktree":"\#($0.element.0)"}"# }.joined(separator: ",")
        }
        return #"{"api":1,"kind":"status","pools":[{"name":"\#(pool)","budget":1,"running":[\#(jobs(true))],"waiting":[\#(jobs(false))]}]}"#
    }

    private func monitor(_ rig: SlotRig, _ control: FakeSlotQueueControl) -> SlotMonitor {
        SlotMonitor(store: rig.store, sessions: rig.state, control: control)
    }

    @Test func prioritizeAsksXcslotForTheSessionsRootAndNeverWritesTheStore() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl()
        let monitor = monitor(rig, control)
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.worktree.id))
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id, minutes: 5))
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id, minutes: 100_000))
        #expect(control.actions == [
            .prioritize(worktree: rig.worktreePath, minutes: 30, exclude: []),
            .prioritize(worktree: rig.projectPath, minutes: 5, exclude: []),
            .prioritize(worktree: rig.projectPath, minutes: 24 * 60, exclude: []),
        ])
        #expect(!FileManager.default.fileExists(atPath: rig.store.root.path))
    }

    @Test func prioritizeLeavesOutNestedSessionsAndQueuedCheckoutsInsideIt() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let session = rig.projectPath + "/trees/session", queued = rig.projectPath + "/trees/other"
        for path in [session, queued] {
            try FileManager.default.createDirectory(atPath: path + "/.git", withIntermediateDirectories: true)
        }
        try await rig.state.insert(Session(
            id: SessionID(host: HostID(rawValue: "t"), local: "nested"), projectID: rig.project.id, name: "nested",
            workspace: .worktree(path: session, branch: "n", baseRef: "main", owned: true), status: .idle,
            agents: [], createdAt: Date(), lastActivityAt: Date()
        ))
        let control = FakeSlotQueueControl(["status": Self.status([(queued, running: false), (rig.projectPath + "/App", running: true)])])
        try await monitor(rig, control).prioritize(SlotPrioritizeParams(sessionID: rig.home.id))
        #expect(control.actions == [.prioritize(worktree: rig.projectPath, minutes: 30, exclude: [queued, session])])
    }

    @Test(arguments: [nil, "garbage", #"{"api":1,"kind":"unavailable","reason":"r"}"#, #"{"api":2,"kind":"status","pools":[]}"#])
    func prioritizeStillRunsWhenTheQueueCantBeRead(_ answer: String?) async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl(["status": answer])
        try await monitor(rig, control).prioritize(SlotPrioritizeParams(sessionID: rig.home.id))
        #expect(control.actions.count == 1)
    }

    /// #1590: the merge queue's worktree goes first, but never over a priority another checkout has.
    @Test func aCheckoutsPriorityLeavesAnotherOneAlone() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        func status(_ worktree: String) -> String {
            #"{"api":1,"kind":"status","pools":[{"name":"xcode","budget":1,"running":[],"waiting":[],"priority":{"worktree":"\#(worktree)","until":"2099-01-01T00:00:00Z"}}]}"#
        }
        let control = FakeSlotQueueControl(["status": status("/other")])
        let monitor = monitor(rig, control)
        await monitor.prioritize(checkout: "/queue", minutes: 5)
        #expect(control.actions.isEmpty)
        control.answer("status", with: status("/queue"))
        await monitor.prioritize(checkout: "/queue", minutes: 5)
        control.answer("status", with: nil)
        await monitor.prioritize(checkout: "/queue", minutes: 5)
        #expect(control.actions == Array(repeating: .prioritize(worktree: "/queue", minutes: 5, exclude: []), count: 2))
    }

    /// The merge queue's hooks into the daemon's services (#1590): a build of its worktree, priority and the assertion.
    @Test func theMergeQueuesHostReachesXcslotAndTheAssertion() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl(["status": Self.status([(rig.projectPath + "/App", running: false)])])
        let monitor = monitor(rig, control)
        let power = await KeepAwakeTests.Rig()
        var host = MergeQueueHost()
        host.connect(slots: monitor, keepAwake: power.keepAwake)
        #expect(await host.isBuilding(rig.projectPath, []))
        #expect(await !host.isBuilding(rig.worktreePath, []))
        #expect(await !host.isBuilding(rig.projectPath, [rig.projectPath + "/App"]), "a worktree inside the folder")
        await host.prioritize(rig.worktreePath, 5)
        #expect(control.actions == [.prioritize(worktree: rig.worktreePath, minutes: 5, exclude: [])])
        await host.working(rig.project.id, true)
        #expect(power.assertion.held)
        control.answer("status", with: nil)
        #expect(await !host.isBuilding(rig.projectPath, []))
        // Without a session side a return is kept, the rest is dropped.
        let entry = MergeQueueEntry(
            id: "e", projectID: rig.project.id, sessionID: rig.home.id, commit: "c", verified: false, position: 0, state: .returned, submittedAt: Date())
        #expect(await host.returned(entry) == .later)
        await host.landed(entry)
        await host.paused(rig.project.id, MergeQueuePause(reason: .person, message: "", at: Date()), nil)
        await power.keepAwake.stop()
    }

    @Test func prioritizeRefusalsNeverReachXcslot() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl()
        let monitor = monitor(rig, control)
        await expectCode(.invalidRequest) { try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id, minutes: 0)) }
        try await rig.state.updateSession(rig.worktree.id) { $0.status = .archived }
        await expectCode(.notFound) { try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.worktree.id)) }
        #expect(control.requests.isEmpty)
    }

    @Test(arguments: [
        nil, "", "garbage", #"{"api":2,"kind":"prioritized"}"#, #"{"api":1,"kind":"cancelled","id":"x"}"#,
        #"{"api":1,"kind":"error","code":"failed","message":"queue unavailable"}"#,
        #"{"api":1,"kind":"error","code":"later","message":"m"}"#,
    ])
    func aPrioritizeXcslotDidntConfirmIsAnInternalError(_ answer: String?) async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = monitor(rig, FakeSlotQueueControl(["prioritize": answer]))
        await expectCode(.internalError) { try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id)) }
    }

    @Test func cancelAsksXcslotForTheJob() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl()
        try await monitor(rig, control).cancel(SlotCancelParams(jobID: "xcode:7"))
        #expect(control.requests == [.cancel(jobID: "xcode:7")])
    }

    @Test(arguments: ["xcode", "xcode:", ":1", "xcode:-1", "xcode:1x"])
    func aMalformedJobIDNeverReachesXcslot(_ id: String) async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl()
        let monitor = monitor(rig, control)
        await expectCode(.invalidRequest) { try await monitor.cancel(SlotCancelParams(jobID: id)) }
        #expect(control.requests.isEmpty)
    }

    @Test(arguments: [
        (#"{"api":1,"kind":"error","code":"notFound","message":"No live job xcode:7"}"#, ProtocolError.Code.notFound),
        (#"{"api":1,"kind":"error","code":"failed","message":"m"}"#, .internalError),
        (#"{"api":1,"kind":"error","code":"later","message":"m"}"#, .internalError),
        (#"{"api":2,"kind":"cancelled"}"#, .internalError),
        ("garbage", .internalError),
        ("", .internalError),
    ])
    func cancelMapsXcslotsAnswerToTheWireCodes(_ answer: String, _ code: ProtocolError.Code) async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = monitor(rig, FakeSlotQueueControl(["cancel": answer]))
        await expectCode(code) { try await monitor.cancel(SlotCancelParams(jobID: "xcode:7")) }
    }

    /// The CLI reads a leading `-` as an option; no such pool holds a job.
    @Test func aJobInAPoolSpelledLikeAnOptionIsNotFound() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl()
        let monitor = monitor(rig, control)
        await expectCode(.notFound) { try await monitor.cancel(SlotCancelParams(jobID: "-x:1")) }
        #expect(control.requests.isEmpty)
    }

    /// `slots.prioritize`'s `notFound` means the session: xcslot's never becomes it.
    @Test func aNotFoundAnswerToPrioritizeIsAnInternalError() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = monitor(rig, FakeSlotQueueControl(["prioritize": #"{"api":1,"kind":"error","code":"notFound","message":"m"}"#]))
        await expectCode(.internalError) { try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id)) }
    }

    /// An `error` document comes with exit 1: its stdout is still the answer.
    @Test func aFailingExitStillReturnsTheDocument() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let script = rig.temp.url.appending(path: "xcslot")
        try FakeExecutable.install("#!/bin/sh\necho document\necho why >&2\nexit 1\n", at: script)
        let output = await XcslotQueueControl(binary: script).run(.status, environment: CoverageEnvironment.adding(to: ["PATH": "/usr/bin:/bin"]))
        #expect(output.map { String(decoding: $0, as: UTF8.self) } == "document\n")
    }

    @Test func aCancelThatCouldntRunIsAnInternalError() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = monitor(rig, FakeSlotQueueControl(["cancel": nil]))
        await expectCode(.internalError) { try await monitor.cancel(SlotCancelParams(jobID: "xcode:7")) }
    }

    @Test func ticketWorktreesAndPoolNamesComeFromTheStatusDocument() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl(["status": Self.status([("/r", running: true), ("/w", running: false)], pool: "screen")])
        let monitor = monitor(rig, control)
        #expect(await monitor.ticketWorktrees() == [TicketPlace(worktree: "/r", running: true), TicketPlace(worktree: "/w", running: false)])
        #expect(await monitor.poolNames() == ["screen", "vm", "xcode"])
        control.answer("status", with: nil)
        #expect(await monitor.ticketWorktrees() == nil)
        #expect(await monitor.poolNames() == ["vm", "xcode"])
    }

    @Test func setBudgetAsksXcslotAndNeverWritesTheStore() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl()
        try await monitor(rig, control).setBudget(pool: "xcode", budget: 6)
        #expect(control.requests == [.budget(pool: "xcode", budget: 6)])
        #expect(!FileManager.default.fileExists(atPath: rig.store.root.path))
    }

    @Test(arguments: [
        (#"{"api":1,"kind":"error","code":"invalidConfig","message":"pools is not an object"}"#, ProtocolError.Code.configFileInvalid),
        (#"{"api":1,"kind":"error","code":"failed","message":"m"}"#, .internalError),
        (#"{"api":1,"kind":"error","code":"notFound","message":"m"}"#, .internalError),
        (#"{"api":1,"kind":"error","code":"later","message":"m"}"#, .internalError),
        (#"{"api":2,"kind":"budget"}"#, .internalError),
        (#"{"api":1,"kind":"cancelled","id":"x"}"#, .internalError),
        ("garbage", .internalError),
        ("", .internalError),
        (nil, .internalError),
    ] as [(String?, ProtocolError.Code)])
    func setBudgetMapsXcslotsAnswerToTheWireCodes(_ answer: String?, _ code: ProtocolError.Code) async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = monitor(rig, FakeSlotQueueControl(["budget": answer]))
        await expectCode(code) { try await monitor.setBudget(pool: "xcode", budget: 2) }
    }

    @Test func theBundledXcslotWritesTheBudgetAndReportsACorruptFile() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = rig.monitor()
        let config = rig.store.root.appending(path: "config.json")
        try await monitor.setBudget(pool: "xcode", budget: 6)
        #expect(TestSlotsConfig.budget("xcode", in: config) == 6)
        try Data("[]".utf8).write(to: config)
        await expectCode(.configFileInvalid) { try await monitor.setBudget(pool: "xcode", budget: 2) }
        #expect(try Data(contentsOf: config) == Data("[]".utf8))
        await monitor.shutdown()
    }

    /// #1299: the real `xcslot` writes it, the status the daemon maps shows it, a corrupt file is refused.
    @Test func theBundledXcslotWritesCoresPerBuildAndReportsACorruptFile() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = rig.monitor()
        let config = rig.store.root.appending(path: "config.json")
        try await monitor.setCoresPerBuild(.cores(7))
        let (snapshot, _) = await monitor.subscribe()
        let xcode = snapshot.pools.first { $0.name == "xcode" }
        #expect(xcode?.coresPerBuild == "7")
        #expect(xcode?.cores == ProcessInfo.processInfo.activeProcessorCount)
        try Data("[]".utf8).write(to: config)
        await expectCode(.configFileInvalid) { try await monitor.setCoresPerBuild(.fair) }
        #expect(try Data(contentsOf: config) == Data("[]".utf8))
        await monitor.shutdown()
    }

    @Test func requestsSpellTheCLIsArguments() {
        #expect(SlotQueueRequest.status.arguments == ["status", "--no-devices", "--json", "--api", "1"])
        #expect(SlotQueueRequest.prioritize(worktree: "/w", minutes: 5, exclude: ["/w/a", "/w/b"]).arguments
            == ["prioritize", "/w", "--minutes", "5", "--exclude", "/w/a", "--exclude", "/w/b", "--json", "--api", "1"])
        #expect(SlotQueueRequest.cancel(jobID: "xcode:7").arguments == ["cancel", "xcode:7", "--json", "--api", "1"])
        #expect(SlotQueueRequest.budget(pool: "xcode", budget: 6).arguments == ["budget", "xcode", "6", "--json", "--api", "1"])
        #expect(SlotQueueRequest.cores("fair").arguments == ["cores", "fair", "--json", "--api", "1"])
    }

    /// Each request is one this build's `xcslot` answers with a document (a usage error prints none).
    @Test func theBundledXcslotAnswersEveryRequest() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = XcslotQueueControl(binary: try FixtureSlotStore.binary())
        let environment = rig.store.environment()
        for request: SlotQueueRequest in [
            .status, .prioritize(worktree: rig.projectPath, minutes: 5, exclude: [rig.worktreePath]), .cancel(jobID: "xcode:7"),
            .budget(pool: "-x", budget: 64), .cores("12"), .timelines,
        ] {
            let output = try #require(await control.run(request, environment: environment))
            #expect(String(decoding: output, as: UTF8.self).contains(#""api":1,"#), "\(request)")
        }
    }

    @Test func aBinaryThatCannotBeRunAnswersNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(await XcslotQueueControl(binary: temp.url.appending(path: "none")).run(.status, environment: [:]) == nil)
        #expect(await XcslotQueueControl(binary: nil).run(.status, environment: [:]) == nil)
    }
}
