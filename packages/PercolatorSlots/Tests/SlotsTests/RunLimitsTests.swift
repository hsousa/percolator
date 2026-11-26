import Foundation
import Slots
import Testing

/// `--max-run` / `--max-idle` parsing (flag > env > default, `0` disables) and the pure strings of the 124 kills and `status`.
@Suite(.timeLimit(.minutes(1))) struct RunLimitsTests {
    func run(_ args: [String], _ environment: [String: String] = [:]) throws -> RunOptions {
        guard case .run(let options) = try CLIParse.parse(args, environment: environment) else { throw UsageError("not run") }
        return options
    }

    @Test func defaultsAre60mAnd10m() throws {
        let options = try run(["run", "--", "true"])
        #expect(options.maxRun == .seconds(3600))
        #expect(options.maxIdle == .seconds(600))
        #expect(options.ignoredMaxRun == nil && options.ignoredMaxIdle == nil)
        #expect(CLIParse.defaultMaxRun == .seconds(3600) && CLIParse.defaultMaxIdle == .seconds(600))
    }

    @Test func flagsOverrideDefaults() throws {
        let options = try run(["run", "--max-run", "2h", "--max-idle", "90s", "--", "true"])
        #expect(options.maxRun == .seconds(7200))
        #expect(options.maxIdle == .seconds(90))
    }

    @Test func environmentOverridesDefaults() throws {
        let options = try run(["run", "--", "true"], ["XCSLOT_MAX_RUN": "30m", "XCSLOT_MAX_IDLE": "45"])
        #expect(options.maxRun == .seconds(1800))
        #expect(options.maxIdle == .seconds(45))
    }

    @Test func flagBeatsEnvironment() throws {
        let env = ["XCSLOT_MAX_RUN": "30m", "XCSLOT_MAX_IDLE": "bogus"]
        let options = try run(["run", "--max-run", "5m", "--max-idle", "7", "--", "true"], env)
        #expect(options.maxRun == .seconds(300))
        #expect(options.maxIdle == .seconds(7))
        // The env was not consulted, so its bad value is not reported.
        #expect(options.ignoredMaxIdle == nil && options.ignoredMaxRun == nil)
    }

    @Test(arguments: ["0", "0s", "0m", "0h"])
    func zeroDisablesFromFlagAndEnvironment(_ zero: String) throws {
        let flag = try run(["run", "--max-run", zero, "--max-idle", zero, "--", "true"])
        #expect(flag.maxRun == .zero && flag.maxIdle == .zero)
        let env = try run(["run", "--", "true"], ["XCSLOT_MAX_RUN": zero, "XCSLOT_MAX_IDLE": zero])
        #expect(env.maxRun == .zero && env.maxIdle == .zero)
        #expect(env.ignoredMaxRun == nil && env.ignoredMaxIdle == nil)
    }

    @Test(arguments: ["abc", "-5", "1.5", "5x", "", "99999999999999999999h"])
    func invalidFlagIsAUsageError(_ text: String) {
        #expect(throws: UsageError.self) { try run(["run", "--max-run", text, "--", "true"]) }
        #expect(throws: UsageError.self) { try run(["run", "--max-idle", text, "--", "true"]) }
    }

    @Test func missingFlagValueIsAUsageError() {
        #expect(throws: UsageError.self) { try run(["run", "--max-run", "--", "true"]) }
        #expect(throws: UsageError.self) { try run(["run", "--max-idle"]) }
    }

    @Test func invalidEnvironmentFallsBackToDefaultAndIsReported() throws {
        let options = try run(["run", "--", "true"], ["XCSLOT_MAX_RUN": "soon", "XCSLOT_MAX_IDLE": "-1"])
        #expect(options.maxRun == .seconds(3600) && options.maxIdle == .seconds(600))
        #expect(options.ignoredMaxRun == "soon" && options.ignoredMaxIdle == "-1")
        #expect(CLIParse.invalidMaxRunWarning("soon") == "xcslot: ignoring invalid XCSLOT_MAX_RUN=soon")
        #expect(CLIParse.invalidMaxIdleWarning("-1") == "xcslot: ignoring invalid XCSLOT_MAX_IDLE=-1")
    }

    @Test func oneInvalidEnvironmentDoesNotAffectTheOther() throws {
        let options = try run(["run", "--", "true"], ["XCSLOT_MAX_RUN": "soon", "XCSLOT_MAX_IDLE": "20s"])
        #expect(options.maxRun == .seconds(3600) && options.ignoredMaxRun == "soon")
        #expect(options.maxIdle == .seconds(20) && options.ignoredMaxIdle == nil)
    }

    @Test func shimRunOptionsUseEnvironmentAndDefaults() {
        func options(_ command: [String], _ environment: [String: String] = [:]) -> RunOptions {
            CLIParse.shimRunOptions(command: command, environment: environment, directory: "/w", root: "/w")
        }
        let plain = options(["xcodebuild"])
        #expect(plain.maxRun == .seconds(3600) && plain.maxIdle == .seconds(600))
        let env = options(["xcodebuild"], ["XCSLOT_MAX_RUN": "3h", "XCSLOT_MAX_IDLE": "0"])
        #expect(env.maxRun == .seconds(10_800) && env.maxIdle == .zero)
        let bad = options(["swift"], ["XCSLOT_MAX_RUN": "x", "XCSLOT_MAX_IDLE": "y"])
        #expect(bad.maxRun == .seconds(3600) && bad.ignoredMaxRun == "x" && bad.ignoredMaxIdle == "y")
    }

    @Test func usageMentionsTheNewFlags() {
        #expect(CLIParse.usage.contains("--max-run"))
        #expect(CLIParse.usage.contains("--max-idle"))
    }

    // MARK: - Messages

    @Test func hungExitCodeMessages() {
        #expect(WaitMessage.exceededMaxRun(.seconds(3600)) == "xcslot: exceeded max run 60m, killed")
        #expect(WaitMessage.exceededMaxRun(.seconds(90)) == "xcslot: exceeded max run 1m30s, killed")
        #expect(WaitMessage.exceededMaxRun(.seconds(7200)) == "xcslot: exceeded max run 120m, killed")
        #expect(WaitMessage.idleKilled(.seconds(600)) == "xcslot: idle for 10m (no output, no CPU), killed")
        #expect(WaitMessage.idleKilled(.seconds(2)) == "xcslot: idle for 2s (no output, no CPU), killed")
    }

    @Test func runningIdleTextNeedsIdleWatchdog() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let admitted = now.addingTimeInterval(-600)
        func ticket(maxIdle: Int?, activity: Date?) -> Ticket {
            Ticket(seq: 1, pid: 2, pool: "xcode", weight: 1, project: "", worktree: "", label: "", command: "", enqueuedAt: admitted,
                   admittedAt: admitted, maxIdle: maxIdle, lastActivityAt: activity)
        }
        #expect(WaitMessage.runningIdle(ticket(maxIdle: 600, activity: nil), now: now) == "idle 10m", "silent run: since admission")
        #expect(WaitMessage.runningIdle(ticket(maxIdle: 600, activity: now.addingTimeInterval(-360)), now: now) == "idle 6m")
        #expect(WaitMessage.runningIdle(ticket(maxIdle: nil, activity: admitted.addingTimeInterval(0.05)), now: now) == nil)
    }

    @Test func idleStatusText() {
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(WaitMessage.idleStatus(lastActivity: now.addingTimeInterval(-5), now: now) == "idle <1m")
        #expect(WaitMessage.idleStatus(lastActivity: now.addingTimeInterval(-360), now: now) == "idle 6m")
        // A clock step backwards must not print a negative age.
        #expect(WaitMessage.idleStatus(lastActivity: now.addingTimeInterval(30), now: now) == "idle <1m")
    }
}
