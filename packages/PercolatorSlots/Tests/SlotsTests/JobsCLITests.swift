import Foundation
import Slots
import Testing

/// `xcslot run`/`shim` pass the ticket's `XCSLOT_JOBS` to `xcodebuild`/`swift` as a flag (#682), end to end. The fake
/// `xcodebuild` (`CLISandbox.fakeXcodebuild`, `sh`) runs `-c 'echo "$0 $*"' build …`: it prints the action and every
/// argument after it, so an appended `-jobs N` shows.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct JobsCLITests {
    let cores = ProcessInfo.processInfo.activeProcessorCount

    private func build(_ box: CLISandbox, _ extra: [String] = []) throws -> [String] {
        [try box.fakeXcodebuild(), "-c", #"echo "$0 $*""#, "build"] + extra
    }

    /// The default "cores per build": twice the fair share.
    private func standard(budget: Int) -> Int { max(1, min(cores, 2 * cores / budget)) }

    private func writeConfig(_ box: CLISandbox, _ text: String) throws {
        let directory = box.home.appending(path: "v1")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: directory.appending(path: "config.json"))
    }

    @Test func aRunAloneGetsTwiceTheFairShareByDefault() async throws {
        let box = try CLISandbox(budget: 3)
        let (status, job) = try await box.run(["run", "--"] + build(box))
        #expect(status == 0)
        #expect(job.stdout == "build -jobs \(standard(budget: 3))\n")
    }

    @Test(arguments: [(#""all""#, Int.max), (#""fair""#, 0), ("1", 1)])
    func theConfiguredSettingCapsALoneRun(_ value: String, _ expected: Int) async throws {
        let box = try CLISandbox(budget: 3)
        try writeConfig(box, #"{"coresPerBuild":\#(value)}"#)
        let jobs = expected == 0 ? max(1, cores / 3) : min(expected, cores)
        let (status, job) = try await box.run(["run", "--"] + build(box))
        #expect(status == 0)
        #expect(job.stdout == "build -jobs \(jobs)\n")
    }

    @Test func theVariableBeatsTheConfigAndAnInvalidOneIsIgnored() async throws {
        let box = try CLISandbox(budget: 3)
        try writeConfig(box, #"{"coresPerBuild":1}"#)
        let all = try await box.run(["run", "--"] + build(box), env: ["XCSLOT_CORES_PER_BUILD": "all"])
        #expect(all.job.stdout == "build -jobs \(cores)\n")
        let invalid = try await box.run(["run", "--"] + build(box), env: ["XCSLOT_CORES_PER_BUILD": "lots"])
        #expect(invalid.job.stdout == "build -jobs 1\n")
    }

    @Test(arguments: [
        "not json", "[]", #"{"coresPerBuild":true}"#, #"{"coresPerBuild":1.5}"#, #"{"coresPerBuild":-4}"#,
        #"{"coresPerBuild":"lots"}"#, #"{"coresPerBuild":{}}"#, #"{"coresPerBuild":1e99}"#,
    ])
    func anUnusableConfigValueReadsAsTheDefault(_ text: String) async throws {
        let box = try CLISandbox(budget: 3)
        try writeConfig(box, text)
        let (status, job) = try await box.run(["run", "--"] + build(box))
        #expect(status == 0)
        #expect(job.stdout == "build -jobs \(standard(budget: 3))\n")
    }

    /// Only the `xcode` pool: other budgets aren't CPU shares.
    @Test func anotherPoolIsNotCapped() async throws {
        let box = try CLISandbox(budget: 3)
        let (status, job) = try await box.run(["run", "--pool", "tests", "--"] + build(box), env: ["XCSLOT_CORES_PER_BUILD": "1"])
        #expect(status == 0)
        #expect(job.stdout == "build -jobs \(cores)\n")
    }

    @Test func aRunAdmittedBesideAnotherGetsItsShare() async throws {
        let box = try CLISandbox(budget: 3)
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let (status, job) = try await box.run(["run", "--"] + build(box))
        #expect(status == 0)
        #expect(job.stdout == "build -jobs \(JobsHint.jobs(cores: cores, weight: 1, used: 1))\n")
        box.go("h")
        #expect(await holder.wait() == 0)
    }

    @Test func theCallersFlagWins() async throws {
        let box = try CLISandbox(budget: 3)
        let (status, job) = try await box.run(["run", "--"] + build(box, ["-jobs", "2"]))
        #expect(status == 0)
        #expect(job.stdout == "build -jobs 2\n")
    }

    @Test func aNestedRunUsesTheInheritedHint() async throws {
        let box = try CLISandbox(budget: 3)
        let (status, job) = try await box.run(["run", "--"] + build(box), env: ["XCSLOT_HELD": "xcode", "XCSLOT_JOBS": "5"])
        #expect(status == 0)
        #expect(job.stdout == "build -jobs 5\n", "passthrough, no ticket of its own")
        #expect(box.tickets().isEmpty)
        let bogus = try await box.run(["run", "--"] + build(box), env: ["XCSLOT_HELD": "xcode", "XCSLOT_JOBS": "lots"])
        #expect(bogus.job.stdout == "build \n", "an unusable inherited value adds nothing")
    }

    @Test func disabledAddsNothing() async throws {
        let box = try CLISandbox(budget: 3)
        let (status, job) = try await box.run(["run", "--"] + build(box), env: ["XCSLOT_DISABLE": "1", "XCSLOT_JOBS": "5"])
        #expect(status == 0)
        #expect(job.stdout == "build \n")
    }

    @Test func theShimAddsTheFlag() async throws {
        let box = try CLISandbox(budget: 3)
        let path = URL(fileURLWithPath: try box.fakeXcodebuild()).deletingLastPathComponent().path + ":/usr/bin:/bin"
        let (status, job) = try await box.run(["shim", "xcodebuild", "--", "-c", #"echo "$0 $*""#, "build"], env: ["PATH": path])
        #expect(status == 0)
        #expect(job.stdout == "build -jobs \(standard(budget: 3))\n", "stderr: \(job.stderr)")
    }

    @Test func aLeasedNestedRunStillGetsTheFlag() async throws {
        let box = try CLISandbox(budget: 3)
        let link = try box.fakeXcodebuild()
        let (status, job) = try await box.run(
            ["run", "--", link, "-c", #"echo "$0 $*""#, "test", "-destination", "id=A"], env: ["XCSLOT_HELD": "xcode", "XCSLOT_JOBS": "4"]
        )
        #expect(status == 0)
        #expect(job.stdout == "test -destination id=A -jobs 4\n", "spawned holding the lease; stderr: \(job.stderr)")
    }
}
