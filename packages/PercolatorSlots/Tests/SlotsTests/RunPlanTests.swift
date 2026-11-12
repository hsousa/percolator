import Foundation
import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct RunPlanTests {
    func parse(_ args: [String], _ environment: [String: String] = [:]) throws(UsageError) -> CLICommand {
        try CLIParse.parse(args, environment: environment)
    }

    func run(_ args: [String], _ environment: [String: String] = [:]) throws -> RunOptions {
        guard case .run(let options) = try parse(args, environment) else { throw UsageError("not run") }
        return options
    }

    // MARK: - Parsing

    @Test func runDefaults() throws {
        let options = try run(["run", "--", "make", "all"])
        #expect(options == RunOptions(pool: "xcode", weight: 1, label: nil, maxWait: .seconds(3600), maxRun: .seconds(3600), maxIdle: .seconds(600), command: ["make", "all"]))
    }

    @Test func runAllOptions() throws {
        let options = try run(["run", "--pool", "vm", "--weight", "2", "--label", "test --ui", "--max-wait", "90", "--", "x", "--", "y"])
        #expect(options == RunOptions(pool: "vm", weight: 2, label: "test --ui", maxWait: .seconds(90), maxRun: .seconds(3600), maxIdle: .seconds(600), command: ["x", "--", "y"]))
    }

    @Test func noWaitIsZeroMaxWait() throws {
        #expect(try run(["run", "--no-wait", "--", "true"]).maxWait == .zero)
        #expect(try run(["run", "--max-wait", "10", "--no-wait", "--", "true"]).maxWait == .zero)
    }

    @Test func maxWaitDefaultsFromEnvironment() throws {
        #expect(try run(["run", "--", "true"], ["XCSLOT_MAX_WAIT": "120"]).maxWait == .seconds(120))
        #expect(try run(["run", "--", "true"], ["XCSLOT_MAX_WAIT": "5m"]).maxWait == .seconds(300))
        #expect(try run(["run", "--", "true"], ["XCSLOT_MAX_WAIT": "bogus"]).maxWait == .seconds(3600))
        #expect(try run(["run", "--max-wait", "7", "--", "true"], ["XCSLOT_MAX_WAIT": "120"]).maxWait == .seconds(7))
    }

    @Test func invalidMaxWaitEnvironmentIsReportedOnlyWhenUsed() throws {
        let bogus = ["XCSLOT_MAX_WAIT": "bogus"]
        #expect(try run(["run", "--", "true"], bogus).ignoredMaxWait == "bogus")
        #expect(try run(["run", "--max-wait", "5", "--", "true"], bogus).ignoredMaxWait == nil)
        #expect(try run(["run", "--no-wait", "--", "true"], bogus).ignoredMaxWait == nil)
        #expect(try run(["run", "--", "true"], ["XCSLOT_MAX_WAIT": "5m"]).ignoredMaxWait == nil)
        #expect(try run(["run", "--", "true"]).ignoredMaxWait == nil)
        #expect(CLIParse.invalidMaxWaitWarning("bogus") == "xcslot: ignoring invalid XCSLOT_MAX_WAIT=bogus")
    }

    @Test(arguments: [
        ["run", "true"],
        ["run"],
        ["run", "--"],
        ["run", "--weight", "0", "--", "true"],
        ["run", "--weight", "x", "--", "true"],
        ["run", "--pool", "Bad_Pool", "--", "true"],
        ["run", "--pool", "", "--", "true"],
        ["run", "--max-wait", "-3", "--", "true"],
        ["run", "--max-wait", "3x", "--", "true"],
        ["run", "--label", "--", "true"],
        ["run", "--bogus", "--", "true"],
        [],
        ["frobnicate"],
        ["status", "--pool", "UP"],
        ["status", "extra"],
        ["prioritize"],
        ["prioritize", "/a", "--for", "zz"],
        ["prioritize", "/a", "--clear"],
        ["sim"],
        ["sim", "register"],
        ["sim", "list", "--xml"],
        ["sim", "prune", "now"],
        ["sim", "ensure"],
        ["sim", "ensure", "--name", "x"],
        ["sim", "ensure", "--type", "iPhone 17"],
        ["sim", "ensure", "--name", "", "--type", "iPhone 17"],
        ["sim", "ensure", "--name", "x", "--type", ""],
        ["sim", "ensure", "--name", "x", "--type", "t", "--runtime"],
        ["sim", "ensure", "--name", "x", "--type", "t", "--bogus"],
    ])
    func usageErrors(_ args: [String]) {
        #expect(throws: UsageError.self) { try parse(args) }
    }

    @Test func statusForms() throws {
        #expect(try parse(["status"]) == .status(json: false, pool: nil))
        #expect(try parse(["status", "--json", "--pool", "vm"]) == .status(json: true, pool: "vm"))
    }

    @Test func prioritizeForms() throws {
        #expect(try parse(["prioritize", "/a/wt"]) == .prioritize(worktree: "/a/wt", duration: nil, clear: false))
        #expect(try parse(["prioritize", "/a/wt", "--for", "2h"]) == .prioritize(worktree: "/a/wt", duration: .seconds(7200), clear: false))
        #expect(try parse(["prioritize", "--clear"]) == .prioritize(worktree: "", duration: nil, clear: true))
    }

    @Test func simForms() throws {
        #expect(try parse(["sim", "register", "ABC"]) == .simRegister(udid: "ABC", worktree: nil))
        #expect(try parse(["sim", "register", "ABC", "--worktree", "/w"]) == .simRegister(udid: "ABC", worktree: "/w"))
        #expect(try parse(["sim", "list"]) == .simList(json: false))
        #expect(try parse(["sim", "list", "--json"]) == .simList(json: true))
        #expect(try parse(["sim", "prune"]) == .simPrune)
        #expect(try parse(["sim", "ensure", "--name", "n", "--type", "iPhone 17"])
            == .simEnsure(name: "n", type: "iPhone 17", runtime: nil, worktree: nil))
        #expect(try parse(["sim", "ensure", "--runtime", "27.0", "--worktree", "/w", "--type", "t", "--name", "n"])
            == .simEnsure(name: "n", type: "t", runtime: "27.0", worktree: "/w"))
    }

    @Test func versionForms() throws {
        #expect(try parse(["--version"]) == .version)
        #expect(try parse(["version"]) == .version)
    }

    @Test(arguments: [
        ("30m", 1800), ("90s", 90), ("2h", 7200), ("45", 45), ("0", 0), (" 10 ", 10),
    ])
    func durations(_ text: String, _ seconds: Int) {
        #expect(CLIParse.duration(text) == .seconds(seconds))
    }

    @Test(arguments: ["", "m", "-1", "1d", "1.5m", "abc", "99999999999999999999"])
    func invalidDurations(_ text: String) {
        #expect(CLIParse.duration(text) == nil)
    }

    // MARK: - Nesting

    @Test func samePoolPassesThrough() {
        #expect(Nesting.decide(pool: "xcode", environment: ["XCSLOT_TICKET": "xcode:12", "XCSLOT_HELD": "xcode"]) == .passthrough)
        #expect(Nesting.decide(pool: "vm", environment: ["XCSLOT_TICKET": "xcode:3", "XCSLOT_HELD": "vm:xcode"]) == .passthrough)
    }

    @Test func lowerRankedPoolWhileHoldingHigherIsRefused() throws {
        guard case .refuse(let message) = Nesting.decide(pool: "vm", environment: ["XCSLOT_TICKET": "xcode:1", "XCSLOT_HELD": "xcode"]) else {
            Issue.record("expected refuse")
            return
        }
        #expect(message.contains("vm"))
        #expect(message.contains("xcode"))
        #expect(Nesting.decide(pool: "xcode", environment: ["XCSLOT_HELD": "zeta"]) != .acquire)
    }

    @Test func higherRankedPoolIsAcquired() {
        #expect(Nesting.decide(pool: "xcode", environment: ["XCSLOT_TICKET": "vm:1", "XCSLOT_HELD": "vm"]) == .acquire)
        #expect(Nesting.decide(pool: "xcode", environment: [:]) == .acquire)
        #expect(Nesting.decide(pool: "other", environment: ["XCSLOT_HELD": "vm:xcode"]) == .acquire)
    }

    // MARK: - JobsHint

    @Test(arguments: [
        (18, 1, 4, 4), (18, 2, 4, 9), (8, 1, 4, 2), (2, 1, 4, 1), (1, 1, 1, 1), (10, 5, 2, 25), (8, 1, 0, 8),
    ])
    func jobsHint(_ cores: Int, _ weight: Int, _ budget: Int, _ expected: Int) {
        #expect(JobsHint.jobs(cores: cores, weight: weight, budget: budget) == expected)
    }

    // MARK: - WaitMessage

    let now = Date(timeIntervalSince1970: 1_000_000)

    func holder(_ seq: UInt64, project: String, worktree: String, label: String, weight: Int, age: TimeInterval) -> Ticket {
        Ticket(
            seq: seq, pid: 100, pool: "xcode", weight: weight, project: project, worktree: worktree, label: label, command: "c",
            enqueuedAt: now.addingTimeInterval(-age - 10), admittedAt: now.addingTimeInterval(-age)
        )
    }

    @Test func waitMessageSpecExample() {
        let result = AdmissionResult.waiting(position: 2, used: 4, budget: 4, holders: [
            holder(1, project: "snout", worktree: "/x/snout/.claude/worktrees/snt-2", label: "test --ui", weight: 2, age: 6 * 60 + 5),
            holder(2, project: "percolator", worktree: "/y/ptr-3", label: "build", weight: 1, age: 70),
        ])
        #expect(WaitMessage.render(pool: "xcode", result: result, now: now)
            == #"xcslot: waiting for xcode (4/4 used, 2nd in line): snout/snt-2 "test --ui" 6m [2], percolator/ptr-3 "build" 1m [1]"#)
    }

    @Test(arguments: [(1, "1st"), (2, "2nd"), (3, "3rd"), (4, "4th"), (11, "11th"), (12, "12th"), (13, "13th"), (21, "21st"), (22, "22nd"), (101, "101st"), (111, "111th")])
    func ordinals(_ n: Int, _ text: String) {
        #expect(WaitMessage.ordinal(n) == text)
    }

    @Test(arguments: [(0.0, "<1m"), (59.0, "<1m"), (60.0, "1m"), (360.0, "6m"), (3599.0, "59m"), (3600.0, "1h00m"), (3900.0, "1h05m"), (-5.0, "<1m")])
    func ages(_ seconds: TimeInterval, _ text: String) {
        #expect(WaitMessage.age(seconds) == text)
    }

    @Test func waitMessageWithoutHolders() {
        let result = AdmissionResult.waiting(position: 3, used: 0, budget: 2, holders: [])
        #expect(WaitMessage.render(pool: "vm", result: result, now: now) == "xcslot: waiting for vm (0/2 used, 3rd in line)")
    }

    @Test func waitMessageUnknownHolder() {
        let unknown = holder(9, project: "", worktree: "", label: "unknown", weight: 1, age: 0)
        let result = AdmissionResult.waiting(position: 1, used: 1, budget: 1, holders: [unknown])
        #expect(WaitMessage.render(pool: "xcode", result: result, now: now) == #"xcslot: waiting for xcode (1/1 used, 1st in line): ? "unknown" <1m [1]"#)
    }

    @Test func admittedRendersEmpty() {
        #expect(WaitMessage.render(pool: "xcode", result: .admitted, now: now).isEmpty)
    }

    @Test(arguments: [(0.4, "0s"), (12.0, "12s"), (252.0, "4m12s"), (3600.0, "1h00m00s"), (3725.0, "1h02m05s")])
    func elapsed(_ seconds: TimeInterval, _ text: String) {
        #expect(WaitMessage.elapsed(seconds) == text)
    }

    @Test func runningAndGaveUpLines() {
        #expect(WaitMessage.running(after: 252) == "xcslot: running after 4m12s")
        #expect(WaitMessage.gaveUp(pool: "xcode", after: .seconds(3600)) == "xcslot: gave up after 60m waiting for xcode")
        #expect(WaitMessage.gaveUp(pool: "vm", after: .seconds(1)) == "xcslot: gave up after 1s waiting for vm")
        #expect(WaitMessage.gaveUp(pool: "vm", after: .seconds(90)) == "xcslot: gave up after 1m30s waiting for vm")
    }
}
