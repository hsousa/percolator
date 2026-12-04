import Foundation
import Slots
import Testing

/// #686: `XCSLOT_QOS=utility` gives a queued run a utility QoS clamp (scheduling priority 20, every descendant too);
/// unset, `default`, an invalid value or a prioritized run keep the caller's. Everything is launched at `.userInitiated`
/// (the test runner's threads are often utility, which a child inherits). The test process may itself run under an
/// `xcslot` utility clamp (a descendant can't lift one), so "default" means "same as a plain child launched alike" and
/// the record's `qos` carries the decision. Each test has its own sandbox.
@Suite(.timeLimit(.minutes(1)))
struct QoSCLITests {
    static let utilityPriority = 20
    static let utility = ["XCSLOT_QOS": "utility"]

    /// `sh` writing its own and its child's scheduling priority (`ps -o pri=`) to `file`, one per line.
    static func reporter(_ file: URL) -> [String] {
        ["sh", "-c", "ps -o pri= -p $$ > '\(file.path)'; sh -c 'ps -o pri= -p $$' >> '\(file.path)'"]
    }

    static func priorities(_ file: URL) -> [Int] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).compactMap {
            Int($0.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber })
        }
    }

    /// Clamped to utility: at most its 20. `ps -o pri` is the decayed priority, which a loaded machine lowers further
    /// (19 on the CI runner, #1234); an unclamped child sits near 31.
    static func clamped(_ priorities: [Int]) -> Bool {
        priorities.count == 2 && priorities.allSatisfy { $0 <= utilityPriority }
    }

    /// Not clamped by xcslot: both above utility, unless the test process itself is clamped (baseline at utility). Not
    /// `== baseline`: xcslot spawns from whichever thread runs the spawn, whose QoS the child inherits.
    static func unclamped(_ priorities: [Int], baseline: Int) -> Bool {
        priorities.count == 2 && priorities.allSatisfy { $0 > utilityPriority || baseline <= utilityPriority }
    }

    /// A child of the test process, outside xcslot.
    static func baseline(_ box: CLISandbox) async throws -> Int {
        let file = box.dir.appending(path: "baseline")
        #expect(try await box.run(["/bin/sh"] + reporter(file).dropFirst(), useBinary: false, qos: .userInitiated).status == 0)
        return try #require(priorities(file).first)
    }

    @Test func aQueuedRunKeepsTheCallersPriorityByDefault() async throws {
        let box = try CLISandbox()
        let baseline = try await Self.baseline(box)
        let file = box.dir.appending(path: "pri")
        #expect(try await box.run(["run", "--"] + Self.reporter(file), qos: .userInitiated).status == 0)
        #expect(Self.unclamped(Self.priorities(file), baseline: baseline), "\(Self.priorities(file))")
        #expect(box.store.history.records().map(\.qos) == ["default"])
    }

    @Test func optInRunsTheRunAndItsDescendantsAtUtility() async throws {
        let box = try CLISandbox()
        let file = box.dir.appending(path: "pri")
        #expect(try await box.run(["run", "--"] + Self.reporter(file), env: Self.utility, qos: .userInitiated).status == 0)
        #expect(Self.clamped(Self.priorities(file)), "\(Self.priorities(file))")
        #expect(box.store.history.records().map(\.qos) == ["utility"])
    }

    @Test func aPrioritizedRunKeepsTheCallersPriority() async throws {
        let box = try CLISandbox()
        let baseline = try await Self.baseline(box)
        let urgent = try box.makeDir("urgent"), plain = try box.makeDir("plain")
        #expect(try await box.run(["prioritize", urgent.path, "--for", "10m"]).status == 0)
        let fast = box.dir.appending(path: "fast"), slow = box.dir.appending(path: "slow")
        #expect(try await box.run(["run", "--"] + Self.reporter(fast), cwd: urgent, env: Self.utility, qos: .userInitiated).status == 0)
        #expect(try await box.run(["run", "--"] + Self.reporter(slow), cwd: plain, env: Self.utility, qos: .userInitiated).status == 0)
        #expect(Self.unclamped(Self.priorities(fast), baseline: baseline), "\(Self.priorities(fast))")
        #expect(Self.clamped(Self.priorities(slow)), "\(Self.priorities(slow))")
        #expect(box.store.history.records().map(\.qos) == ["default", "utility"])
    }

    @Test func anInvalidValueWarnsAndKeepsDefault() async throws {
        let box = try CLISandbox()
        let baseline = try await Self.baseline(box)
        let file = box.dir.appending(path: "pri")
        let (status, job) = try await box.run(["run", "--"] + Self.reporter(file), env: ["XCSLOT_QOS": "background"], qos: .userInitiated)
        #expect(status == 0)
        #expect(job.stderr.contains(RunQoS.invalidWarning("background")))
        #expect(Self.unclamped(Self.priorities(file), baseline: baseline), "\(Self.priorities(file))")
        #expect(box.store.history.records().map(\.qos) == ["default"])
    }

    /// Unqueued paths (here `XCSLOT_DISABLE=1`) `exec` the command unchanged, opt-in or not.
    @Test func anUnqueuedRunKeepsTheCallersPriority() async throws {
        let box = try CLISandbox()
        let baseline = try await Self.baseline(box)
        let file = box.dir.appending(path: "pri")
        let env = ["XCSLOT_DISABLE": "1", "XCSLOT_QOS": "utility"]
        #expect(try await box.run(["run", "--"] + Self.reporter(file), env: env, qos: .userInitiated).status == 0)
        #expect(Self.unclamped(Self.priorities(file), baseline: baseline), "\(Self.priorities(file))")
    }
}
