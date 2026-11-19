import Foundation
import Slots
import Testing

/// `xcslot run` keeps a second run on one build folder waiting (#815), whatever the budget; each test has its own sandbox.
/// The folder comes from `XCSLOT_BUILD_DIR` (what `test.sh` package lanes pass; `BuildFolderTests` covers the commands).
@Suite(.timeLimit(.minutes(1)))
struct BuildFolderCLITests {
    @Test func aSecondRunOnTheSameFolderWaitsAndOthersDoNot() async throws {
        let box = try CLISandbox(budget: 3)
        let folder = box.dir.appending(path: "pkg/.build").path
        let shared = [BuildState.folderVariable: "pkg/.build"]
        let first = try box.launch(["run", "--label", "first", "--"] + box.blocker("a"), env: shared)
        #expect(await eventually { box.orderLines() == ["a-start"] })
        let second = try box.launch(["run", "--label", "second", "--"] + box.blocker("b"), env: shared)
        #expect(await eventually { second.stderr.contains("xcslot: waiting: \(folder) in use by ") })
        #expect(second.stderr.contains(#""first (cold)""#), "\(second.stderr)")
        // Another folder and an unknown one run beside the holder.
        #expect(try await box.run(["run", "--"] + box.marker("other"), env: [BuildState.folderVariable: "other/.build"]).status == 0)
        #expect(try await box.run(["run", "--"] + box.marker("unknown")).status == 0)
        #expect(box.orderLines() == ["a-start", "other", "unknown"])

        let status = try await box.run(["status"])
        #expect(status.job.stdout.contains(#"folder in use by "#), "\(status.job.stdout)")
        let json = try await box.run(["status", "--json"])
        #expect(json.job.stdout.contains(#""buildFolder""#))

        box.go("a")
        #expect(await first.wait() == 0)
        #expect(await eventually { box.orderLines().contains("b-start") })
        box.go("b")
        #expect(await second.wait() == 0)
        let records = box.store.history.records().sorted { $0.seq < $1.seq }
        let byLabel = Dictionary(records.map { ($0.label, $0) }) { a, _ in a }
        #expect(byLabel["first"]?.buildFolder == folder && byLabel["first"]?.folderWait == nil)
        #expect(byLabel["second"]?.buildFolder == folder && byLabel["second"]?.folderWait == true)
        let history = try await box.run(["history"])
        #expect(history.job.stdout.contains("  waited for build folder \(folder)"), "\(history.job.stdout)")
    }

    @Test func givingUpOnAHeldFolderNamesIt() async throws {
        let box = try CLISandbox(budget: 2)
        let folder = box.dir.appending(path: "f").path
        let holder = try box.launch(["run", "--"] + box.blocker("h"), env: [BuildState.folderVariable: folder])
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let (status, job) = try await box.run(["run", "--max-wait", "1", "--", "true"], env: [BuildState.folderVariable: folder])
        #expect(status == 75)
        #expect(job.stderr.contains("xcslot: gave up after 1s waiting for \(folder)"), "\(job.stderr)")
        box.go("h")
        #expect(await holder.wait() == 0)
    }
}
