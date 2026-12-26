import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The merge queue's builds as xcslot lists them (#1607).
@Suite(.timeLimit(.minutes(1))) struct SlotLandingBuildsTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private static func run(_ id: Int, _ worktree: String, at offset: Double = 0, _ more: String = "") -> String {
        let date = ISO8601DateFormatter().string(from: start.addingTimeInterval(offset))
        return #"{"jobID":"xcode:\#(id)","pool":"xcode","label":"test \#(id)","command":"swift test","project":"p","worktree":"\#(worktree)","enqueuedAt":"\#(date)"\#(more)}"#
    }

    private static func date(_ name: String, _ offset: Double) -> String {
        #","\#(name)":"\#(ISO8601DateFormatter().string(from: start.addingTimeInterval(offset)))""#
    }

    private static func timelines(_ runs: [String]) -> String {
        #"{"api":1,"kind":"timelines","timelines":[\#(runs.joined(separator: ","))]}"#
    }

    @Test func onlyTheWorktreesOwnRecentTopLevelBuilds() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let checkout = rig.worktreePath
        let control = FakeSlotQueueControl(["timelines": Self.timelines([
            // xcslot's `startedAt` is when it was called, also for one that waits.
            Self.run(9, checkout, at: 50, Self.date("startedAt", 50) + #","ended":false"#),
            Self.run(8, checkout + "/sub", at: 40, Self.date("startedAt", 41) + #","ended":false"#),
            Self.run(7, checkout, at: 30, Self.date("startedAt", 31) + Self.date("endedAt", 91) + #","ended":true,"exit":0"#),
            Self.run(6, checkout, at: 20, Self.date("startedAt", 21) + Self.date("endedAt", 22) + #","ended":true,"exit":65"#),
            Self.run(5, checkout, at: 10, #","ended":true"#),
            Self.run(4, checkout, at: 12, #","ended":false,"parent":"xcode:5""#),
            Self.run(3, rig.projectPath, at: 12, #","ended":false"#),
            Self.run(2, "", at: 12, #","ended":false"#),
            Self.run(1, checkout, at: -60, #","ended":true,"exit":0"#),
        ])])
        let monitor = SlotMonitor(store: rig.store, sessions: rig.state, control: control)
        let canonical = URL(fileURLWithPath: checkout, isDirectory: true).canonicalized.path
        func job(_ id: Int, _ state: SlotJobState, position: Int? = nil, admittedAt: Date? = nil) -> SlotJob {
            SlotJob(id: "xcode:\(id)", pool: "xcode", weight: 1, state: state, position: position, project: "p", worktree: checkout, sessionID: nil,
                    label: "l", command: "c", enqueuedAt: Self.start, admittedAt: admittedAt)
        }
        let live = [job(8, .running, admittedAt: Self.start.addingTimeInterval(45)), job(9, .waiting, position: 2)]
        let builds = try #require(await monitor.landingBuilds(in: canonical, step: .checks, since: Self.start, live: live))
        #expect(builds.map(\.position) == [nil, nil, nil, nil, 2] && builds[3].startedAt == Self.start.addingTimeInterval(45) && builds[4].startedAt == nil)
        #expect(builds.map(\.id) == ["xcode:5", "xcode:6", "xcode:7", "xcode:8", "xcode:9"])
        #expect(builds.map(\.state) == [.ended, .failed, .passed, .running, .waiting])
        #expect(builds.map(\.seconds) == [nil, 1, 60, nil, nil] && builds.first?.label == "test 5")
        control.answer("timelines", with: nil)
        #expect(await monitor.landingBuilds(in: canonical, step: .checks, since: Self.start) == nil)
    }

    /// 1 failed; 2 is its second run. Only xcslot's word counts, not how 2 ended, and only on a failure.
    @Test(arguments: [
        (#""exit":1,"rerun":"running""#, #""ended":false"#, SlotRerun.running), (#""exit":1,"rerun":"running""#, #""ended":true"#, .running),
        (#""exit":1,"rerun":"passed""#, #""ended":true,"exit":0"#, .passed), (#""exit":1"#, #""ended":true,"exit":0"#, nil),
        (#""exit":1"#, #""ended":true,"exit":1"#, nil), (#""exit":1,"rerun":"soon""#, #""ended":false"#, nil),
        (#""exit":0,"rerun":"passed""#, #""ended":true,"exit":0"#, nil),
    ] as [(String, String, SlotRerun?)]) func aFailedBuildSaysWhatItsSecondRunDid(_ first: String, _ second: String, _ rerun: SlotRerun?) async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl(["timelines": Self.timelines([
            Self.run(2, rig.worktreePath, at: 20, #","rerunOf":"xcode:1",\#(second)"#), Self.run(1, rig.worktreePath, at: 10, #","ended":true,\#(first)"#),
        ])])
        let monitor = SlotMonitor(store: rig.store, sessions: rig.state, control: control)
        let runs = try await monitor.timelines()
        #expect(runs.map(\.rerun) == [nil, rerun] && runs.map(\.rerunOf) == ["xcode:1", nil])
        let canonical = URL(fileURLWithPath: rig.worktreePath, isDirectory: true).canonicalized.path
        let builds = try #require(await monitor.landingBuilds(in: canonical, step: .checks, since: Self.start))
        #expect(builds.map(\.rerun) == [rerun, nil] && builds.map(\.rerunOf) == [nil, "xcode:1"])
    }

    /// A second run that waits for a simulator, or is judged, changes nothing in the queue.
    @Test func whatTheQueueDoesNotSeeIsReadAgain() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        func list(_ rerun: String) -> String { Self.timelines([Self.run(1, rig.worktreePath, at: 10, #","ended":true,"exit":1\#(rerun)"#)]) }
        // The first read fails.
        let control = FakeSlotQueueControl(["timelines": nil])
        let clock = ManualClock()
        let monitor = SlotMonitor(store: rig.store, sessions: rig.state, pollInterval: .seconds(3600), clock: clock, control: control)
        let canonical = URL(fileURLWithPath: rig.worktreePath, isDirectory: true).canonicalized.path
        let ticket = try rig.enqueue(in: rig.worktreePath)
        defer { ticket.release() }
        var changes = monitor.landingBuildChanges(in: canonical, step: .checks, since: Self.start).makeAsyncIterator()
        func reads() -> Int { control.requests.count { $0 == .timelines } }
        #expect(await waitFor { reads() == 1 })
        control.answer("timelines", with: list(""))
        let pump = Task {
            while !Task.isCancelled {
                clock.advance(by: .seconds(1))
                await Task.yield()
            }
        }
        defer { pump.cancel() }
        #expect(await changes.next()?.map(\.rerun) == [nil])
        control.answer("timelines", with: list(#","rerun":"running""#))
        #expect(await changes.next()?.map(\.rerun) == [.running])
        let seen = reads()
        #expect(await waitFor { reads() > seen + 2 * SlotMonitor.quickReads }, "as long as it takes")
        control.answer("timelines", with: list(#","rerun":"passed""#))
        #expect(await changes.next()?.map(\.rerun) == [.passed])
        let done = reads()
        #expect(await staysFalse(for: .milliseconds(200)) { reads() > done })
        await monitor.shutdown()
        while await changes.next() != nil {}
    }

    @Test func readingAgainEnds() {
        func build(_ id: Int, _ state: LandingSummary.Build.State, _ rerun: SlotRerun? = nil, of first: String? = nil) -> LandingSummary.Build {
            .init(id: "xcode:\(id)", step: .checks, label: "l", state: state, rerun: rerun, rerunOf: first)
        }
        let second = SlotJob(id: "xcode:2", pool: "xcode", weight: 1, state: .running, position: nil, project: "p", worktree: "/w", sessionID: nil,
                             label: "l", command: "c", enqueuedAt: Self.start, admittedAt: nil)
        func again(_ builds: [LandingSummary.Build]?, live: [SlotJob] = [], reads: Int = 100) -> Bool {
            SlotMonitor.changesUnseen(builds, live: live, reads: reads)
        }
        #expect(again(nil) && again([build(1, .failed, .running)]) && again([build(1, .failed)], reads: 0))
        #expect(!again([build(1, .failed)]) && !again([build(1, .passed), build(3, .running), build(4, .failed, .passed)], reads: 0))
        let pair = [build(1, .failed, .running), build(2, .running, of: "xcode:1")]
        #expect(!again(pair, live: [second], reads: 0) && again(pair), "the queue tells while it is there")
    }

    @Test func theQueueSeesThemThroughItsHost() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let control = FakeSlotQueueControl(["timelines": Self.timelines([Self.run(1, rig.worktreePath, at: 0, #","ended":false"#)])])
        let monitor = SlotMonitor(store: rig.store, sessions: rig.state, pollInterval: .milliseconds(100), control: control)
        var host = MergeQueueHost()
        host.connect(slots: monitor, keepAwake: nil)
        let canonical = URL(fileURLWithPath: rig.worktreePath, isDirectory: true).canonicalized.path
        #expect(await host.builds(canonical, .push, Self.start)?.map(\.step) == [.push])
        var changes = await host.buildChanges(canonical, .checks, Self.start).makeAsyncIterator()
        _ = await waitFor { await monitor.subscriberCount() == 1 }
        let ticket = try rig.enqueue(in: rig.worktreePath)
        #expect(await changes.next()?.map(\.id) == ["xcode:1"])
        ticket.release()
        await monitor.shutdown()
        while await changes.next() != nil {}
    }
}
