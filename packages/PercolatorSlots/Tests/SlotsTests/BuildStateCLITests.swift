import Foundation
import Slots
import Testing

/// Cold-run detection end to end (#751): `xcslot run` records `cold` on the ticket and its history record, keys
/// `--weight auto` on it, shows it in `status`, strips `XCSLOT_BUILD_DIR` from the child; `xcslot cold-state` prints it.
@Suite(.timeLimit(.minutes(1)))
struct BuildStateCLITests {
    func folder(_ box: CLISandbox, _ name: String, database: String? = nil) throws -> URL {
        let url = box.dir.appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let database {
            let file = url.appending(path: database)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        return url
    }

    @Test func buildDirVariableDecidesAndIsStrippedFromTheChild() async throws {
        let box = try CLISandbox()
        let empty = try folder(box, "empty")
        let built = try folder(box, "built", database: "build.db")
        let seen = box.dir.appending(path: "seen")
        let child = ["sh", "-c", "echo \"${XCSLOT_BUILD_DIR-unset}\" >> '\(seen.path)'"]
        #expect(try await box.run(["run", "--label", "a", "--"] + child, env: ["XCSLOT_BUILD_DIR": empty.path]).status == 0)
        #expect(try await box.run(["run", "--label", "a", "--"] + child, env: ["XCSLOT_BUILD_DIR": built.path]).status == 0)
        #expect(try await box.run(["run", "--label", "a", "--"] + child).status == 0)
        #expect(box.store.history.records().map(\.cold) == [true, false, nil])
        #expect(try String(contentsOf: seen, encoding: .utf8) == "unset\nunset\nunset\n")
    }

    @Test func xcodebuildArgumentsDecideWithoutTheVariable() async throws {
        let box = try CLISandbox()
        let xcodebuild = try box.fakeXcodebuild()
        let derived = try folder(box, "dd", database: "Build/Intermediates.noindex/XCBuildData/build.db")
        try FileManager.default.createDirectory(at: derived.appending(path: "Build/Products/Debug"), withIntermediateDirectories: true)
        func build(_ configuration: String) -> [String] {
            ["run", "--", xcodebuild, "-c", "exit 0", "build", "-derivedDataPath", derived.path, "-configuration", configuration,
             "-destination", "platform=macOS"]
        }
        #expect(try await box.run(build("Debug")).status == 0)
        #expect(try await box.run(build("Release")).status == 0)
        #expect(box.store.history.records().map(\.cold) == [false, true])
    }

    /// Cold and warm runs of one label get separate history weights.
    @Test func autoWeightUsesTheColdKey() async throws {
        let box = try CLISandbox(budget: 3)
        let empty = try folder(box, "empty")
        let built = try folder(box, "built", database: "build.db")
        let run = ["run", "--weight", "auto", "--label", "lane", "--", "true"]
        #expect(try await box.run(run, env: ["XCSLOT_BUILD_DIR": built.path]).status == 0)
        let project = try #require(box.store.history.records().first).project
        // Five cold runs that kept every core busy: the cold key suggests the whole budget.
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let end = Date()
        for seq in 100..<105 {
            try box.store.history.append(RunRecord(
                pool: "xcode", seq: UInt64(seq), pid: 1, label: "lane", command: "c", project: project, worktree: box.dir.path, weight: 3,
                budget: 3, usedAtAdmission: 0, jobs: cores, cores: cores, enqueuedAt: end.addingTimeInterval(-60),
                admittedAt: end.addingTimeInterval(-60), endedAt: end, exit: 0, cpuSeconds: Double(cores) * 60, peakMemoryBytes: nil,
                cold: true
            ))
        }
        #expect(try await box.run(run, env: ["XCSLOT_BUILD_DIR": built.path]).status == 0)
        #expect(try await box.run(run, env: ["XCSLOT_BUILD_DIR": empty.path]).status == 0)
        let records = box.store.history.records().suffix(2)
        #expect(records.map(\.weight) == [1, 3], "warm keeps its fallback, cold takes the cold key's suggestion")
        #expect(records.map(\.cold) == [false, true])
    }

    @Test func statusShowsACold() async throws {
        let box = try CLISandbox()
        let empty = try folder(box, "empty")
        let holder = try box.launch(["run", "--label", "lane", "--"] + box.blocker("h"), env: ["XCSLOT_BUILD_DIR": empty.path])
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let (status, job) = try await box.run(["status"])
        #expect(status == 0)
        #expect(job.stdout.contains("lane (cold)"), "\(job.stdout)")
        box.go("h")
        #expect(await holder.wait() == 0)
    }

    @Test func coldStatePrintsTheFolderAndState() async throws {
        let box = try CLISandbox()
        let root = try folder(box, "root")
        let env = ["XCSLOT_DERIVED_DATA_ROOT": root.path]
        let project = "/p/App.xcodeproj"
        let expected = "\(root.path)/App-\(BuildState.derivedDataHash(project))"
        let (cold, coldJob) = try await box.run(["cold-state", "--", "xcodebuild", "build", "-project", project], env: env)
        #expect(cold == 0)
        #expect(coldJob.stdout == "cold \(expected)\n")
        try FileManager.default.createDirectory(atPath: expected + "/Build/Intermediates.noindex/XCBuildData", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: expected + "/Build/Intermediates.noindex/XCBuildData/build.db", contents: nil)
        #expect(try await box.run(["cold-state", "--", "xcodebuild", "build", "-project", project], env: env).job.stdout == "warm \(expected)\n")
        #expect(try await box.run(["cold-state", "--", "true"]).job.stdout == "unknown\n")
        let scratch = box.dir.appending(path: "s").path
        #expect(try await box.run(["cold-state", "--", "swift", "test", "--scratch-path", scratch]).job.stdout == "cold \(scratch)\n")
        #expect(try await box.run(["cold-state"]).status == 64)
    }
}
